import Foundation
import Virtualization
import ViyProtocol

/// Hands connections for copies to whoever waits for their token.
@MainActor final class TransferHub: NSObject, VZVirtioSocketListenerDelegate {
    private var waiting: [String: CheckedContinuation<FrameSocket, any Error>] = [:]
    private let listener = VZVirtioSocketListener()

    override init() { super.init(); listener.delegate = self }

    func listen(on device: VZVirtioSocketDevice) { device.setSocketListener(listener, forPort: transferPort) }

    nonisolated func listener(_ l: VZVirtioSocketListener, shouldAcceptNewConnection c: VZVirtioSocketConnection, from d: VZVirtioSocketDevice) -> Bool {
        let fd = dup(c.fileDescriptor)
        guard fd >= 0 else { return false }
        accept(FrameSocket(fd: fd))
        return true
    }

    /// The token comes first. A connection that nobody waits for is dropped.
    nonisolated func accept(_ s: FrameSocket) {
        Thread.detachNewThread {
            s.setReceiveTimeout(seconds: 5)
            guard case .json(let d)? = try? s.receive(), d.count < 100 else { return }
            let token = String(decoding: d, as: UTF8.self)
            Task { @MainActor in self.waiting.removeValue(forKey: token)?.resume(returning: s) }
        }
    }

    /// Asks the guest for a connection and does the work on it. An error of either side ends both.
    func run<T: Sendable>(ask: @escaping @MainActor (_ token: String) async throws -> JSONValue, connectTimeout: Double = 20,
                          _ work: @escaping @Sendable (FrameSocket) throws -> T) async throws -> T {
        let token = UUID().uuidString
        let guest = Task { @MainActor in
            // The guest may refuse before it ever connects.
            do { return try await ask(token) } catch { waiting.removeValue(forKey: token)?.resume(throwing: error); throw error }
        }
        let timer = Task { @MainActor in
            try await Task.sleep(for: .seconds(connectTimeout))
            waiting.removeValue(forKey: token)?.resume(throwing: ViyError(.timeout, "The guest tools did not connect for the copy."))
        }
        defer { timer.cancel() }
        let socket = try await withCheckedThrowingContinuation { waiting[token] = $0 }
        timer.cancel()
        socket.setReceiveTimeout(seconds: 120)
        // The copy itself would only notice a pause after two minutes.
        Task { do { _ = try await guest.value } catch let e as ViyError where e.code == .vmPaused { socket.shutdown() } catch {} }
        let result: T
        do { result = try await offMain { defer { socket.close() }; return try work(socket) } } catch {
            // The side that did not break the connection only knows that it broke.
            do { _ = try await guest.value } catch let e as ViyError where error as? ViyError == Transfer.broken { throw e } catch {}
            throw error
        }
        _ = try await guest.value
        return result
    }
}

enum FileMethods {
    @MainActor static func copy(_ params: JSONValue, _ host: VMHost) async throws -> JSONValue {
        let r: CopyRequest = try params.decode()
        guard r.hostPath.hasPrefix("/") else { throw ViyError(.badRequest, "Give the whole path on this Mac, not \"\(r.hostPath)\".") }
        let up = r.direction == .toVM, replace = r.replace ?? false, still = PolicyDesk.still
        if !up { try Transfer.check(r.hostPath, asked: r.vmPath, replace: replace) }
        var key = ""
        let (result, question, ended) = await ConsentWatch(source: host).during({ try await host.transfers.run(ask: { token in
            key = token
            return try await host.guest.call(.root, "files.transfer", JSONValue(encoding: TransferRequest(token: token, receive: up, path: r.vmPath, replace: replace)), timeout: 6 * 3600)
        }) { s in up ? try Transfer.send(r.hostPath, s, still: still) : try Transfer.receive(r.hostPath, asked: r.vmPath, replace: replace, s, still: still) } }, end: { await CommandMethods.end(key, host) })
        // One that came to its end in spite of the question is a copy like any other.
        if ended, case .failure = result, let question { throw ViyError(.consentNeeded, "macOS asks on the screen of the VM: \(question) The copy waited for the answer and was ended.", hint: ConsentWatch.hint) }
        return try JSONValue(encoding: result.get())
    }

    private struct Update: Decodable { var path: String }

    /// Sends the package, then waits until the new tools have connected.
    @MainActor static func updateTools(_ params: JSONValue, _ host: VMHost) async throws -> JSONValue {
        let r: Update = try params.decode()
        let old = host.guest.parts
        _ = try await host.transfers.run(ask: { token in
            try await host.guest.call(.root, "tools.update", JSONValue(encoding: TransferRequest(token: token, receive: true, path: "", replace: false)), timeout: 120)
        }) { try Transfer.send(r.path, $0) }
        let end = ContinuousClock.now + .seconds(60)
        while .now < end {
            let new = host.guest.parts
            if old.allSatisfy({ new[$0.key] != nil && new[$0.key] !== $0.value }) { return try JSONValue(encoding: await host.status()) }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw ViyError(.timeout, "The new guest tools did not connect in 60 seconds.", hint: "In the VM see /var/log/com.machscout.viyvm.guest-update.log, or install from the disk image build/ViyGuestTools.img.")
    }
}
