import Foundation
import ViyProtocol

/// One connected part of the guest tools. What it sends is not trusted: anything odd ends the connection.
final class GuestConnection: @unchecked Sendable {
    let hello: Hello
    /// The runner dialed the guest for it, so nobody but the real part can have answered.
    let proven: Bool
    private let socket: FrameSocket
    private let lock = NSLock()
    private var waiting: [UInt64: CheckedContinuation<JSONValue, any Error>] = [:]
    private var nextID: UInt64 = 1
    private var closed = false
    /// While the VM is paused it can't answer the pings, and for a while after that the last word from it is old.
    private var paused = false, wentOn: ContinuousClock.Instant?
    // Writing may block on a guest that does not read; callers must not.
    private let writes = DispatchQueue(label: "com.machscout.viyvm.guest-tools.write")

    private init(hello: Hello, proven: Bool, socket: FrameSocket) { self.hello = hello; self.proven = proven; self.socket = socket }

    struct Callbacks: Sendable {
        var opened: @Sendable (GuestConnection) -> Void
        var event: @Sendable (GuestConnection, GuestEvent) -> Void
        var closed: @Sendable (GuestConnection) -> Void
        /// Throws what a guest that has called by itself gets instead of a link.
        var called: @Sendable (Hello) throws -> Void = { _ in }
        /// With `true` as soon as there is a link, else when it is clear that there will be none.
        var settled: @Sendable (Bool) -> Void = { _ in }
    }

    /// Serves the socket on a thread of its own until it ends. With `wanted` it is one that the runner has dialed, for this part.
    static func serve(_ socket: FrameSocket, wanted: PeerRole? = nil, ping: Double = pingInterval, timeout: Double = linkTimeout, _ on: Callbacks) {
        Thread.detachNewThread {
            var linked = false
            defer { if !linked { on.settled(false) } }
            do {
                socket.setReceiveTimeout(seconds: min(5, timeout))
                if let wanted { try socket.send(DialedLink.ask(for: wanted)) }
                guard case .hello(let hello)? = try socket.receiveMessage() else { return }
                do {
                    guard hello.role != .client else { throw ViyError(.badRequest, "Guests can't be clients.") }
                    if let wanted { guard hello.role == wanted else { throw ViyError(.badRequest, "The \(hello.role.rawValue) part answered for the \(wanted.rawValue) part.") } } else { try on.called(hello) }
                    try socket.send(.welcome(try handshake(hello)))
                } catch let e as ViyError {
                    if e.code != .linkDialed { log("guest refused: \(e)") }
                    try socket.send(.response(Response(id: 0, error: e))); return
                }
                let c = GuestConnection(hello: hello, proven: wanted != nil, socket: socket)
                socket.setReceiveTimeout(seconds: timeout)
                let timer = DispatchSource.makeTimerSource(queue: c.writes)
                timer.schedule(deadline: .now() + ping, repeating: ping)
                // Pings to a paused VM would fill what it has to read, and then hold up everything that is sent.
                timer.setEventHandler { if !c.lock.withLock({ c.paused }) { try? socket.send(.ping) } }
                timer.resume()
                linked = true
                on.opened(c); on.settled(true)
                defer { timer.cancel(); c.end(); on.closed(c) }
                while true {
                    let next: Message?
                    do { next = try socket.receiveMessage() } catch let e as FrameSocket.Failure where e.timedOut && c.mayBeSilent(timeout) { continue }
                    guard let message = next else { break }
                    switch message {
                    case .pong: break
                    case .event(let e): on.event(c, e)
                    case .response(let r): c.take(r.id)?.resume(with: r.error.map { .failure($0) } ?? .success(r.result ?? .null))
                    default: throw ViyError(.badRequest, "unexpected message")
                    }
                }
            } catch { log("guest link lost: \(error)") }
        }
    }

    /// The link holds over a pause of the VM. Nothing is sent meanwhile: it would be done after the pause, when nobody expects it any more.
    func pause(_ on: Bool) { lock.withLock { paused = on; if !on { wentOn = .now } } }
    private func mayBeSilent(_ timeout: Double) -> Bool { lock.withLock { paused || wentOn.map { $0.duration(to: .now) < .seconds(timeout) } ?? false } }

    func call(_ method: String, _ params: JSONValue = .object([:]), timeout: Double = 10) async throws -> JSONValue {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed { lock.unlock(); return continuation.resume(throwing: Self.gone) }
            if paused { lock.unlock(); return continuation.resume(throwing: Paused.refusal) }
            let id = nextID; nextID += 1
            waiting[id] = continuation
            lock.unlock()
            writes.async { [self] in
                do { try socket.send(.request(Request(id: id, method: method, params: params))) } catch { take(id)?.resume(throwing: Self.gone) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                take(id)?.resume(throwing: ViyError(.timeout, "The guest did not answer \(method) in \(Int(timeout.rounded(.up))) seconds.", hint: hello.role == .session ? Self.frozen : nil))
            }
        }
    }

    /// Whoever waits for an answer learns at once that the VM stands still.
    func interrupt() {
        lock.lock(); let left = waiting; waiting = [:]; lock.unlock()
        left.values.forEach { $0.resume(throwing: Paused.interruption) }
    }

    func close() { socket.shutdown() }

    /// The one waiting for this answer, once.
    private func take(_ id: UInt64) -> CheckedContinuation<JSONValue, any Error>? { lock.lock(); defer { lock.unlock() }; return waiting.removeValue(forKey: id) }

    private func end() {
        lock.lock(); closed = true; let left = waiting; waiting = [:]; lock.unlock()
        left.values.forEach { $0.resume(throwing: Self.gone) }
    }

    /// Seen three times in one night, on macOS 13.6 and 27.3.1; the longest had not come back after two minutes. The link holds then.
    static let frozen = "The screen of the VM may have frozen. If the clock in its menu bar stands still, restart it: viy stop <vm> --force, then viy start <vm>."
    static let gone = ViyError(.guestNotConnected, "The guest tools are not connected.", hint: "Wait for the guest to start, or check that the guest tools are installed.")
}
