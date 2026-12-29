import Foundation
import ViyProtocol

public func log(_ text: String) {
    FileHandle.standardError.write(Data("\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) \(text)\n".utf8))
}

/// The guest's side of the link: dials the host, answers its requests, sends events, and dials again when the link breaks.
public final class HostLink: @unchecked Sendable {
    public typealias Handler = @Sendable (JSONValue) throws -> JSONValue
    private let hello: @Sendable () -> Hello
    private let handlers: [String: Handler]
    private let connect: @Sendable () -> Int32?
    private let inbox: LinkInbox?
    private let retry: ClosedRange<Double>
    private let timeout: Double
    private let lock = NSLock()
    private var socket: FrameSocket?
    private let work = DispatchQueue(label: "com.machscout.viyvm.requests", attributes: .concurrent)
    // Events keep their order and never hold up the thread that found them.
    private let events = DispatchQueue(label: "com.machscout.viyvm.events")

    public init(hello: @escaping @Sendable () -> Hello, handlers: [String: Handler], inbox: LinkInbox? = nil, retry: ClosedRange<Double> = 0.5...5,
                timeout: Double = linkTimeout, connect: @escaping @Sendable () -> Int32? = { HostLink.dialHost() }) {
        self.hello = hello; self.handlers = handlers; self.inbox = inbox; self.retry = retry; self.timeout = timeout; self.connect = connect
    }

    public func start() { Thread.detachNewThread { while true { self.serveOnce() } } }

    private var delay = 0.0

    /// One connection from dialing to its end, or one failed attempt.
    func serveOnce() {
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        delay = min(max(delay * 2, retry.lowerBound), retry.upperBound)
        let port = inbox?.open(); defer { inbox?.shut() }
        guard let fd = connect() else { return }
        var s = FrameSocket(fd: fd)
        do {
            func greet() throws -> Message? { s.setReceiveTimeout(seconds: min(5, timeout)); var h = hello(); h.port = port; try s.send(.hello(h)); return try s.receiveMessage() }
            var answer = try greet()
            var dialed = false
            // A runner that knows how proves whom it talks to by dialing itself. An older one takes this connection.
            if let inbox, case .response(let r)? = answer, r.error?.code == .linkDialed {
                guard let fd = inbox.take(seconds: min(5, timeout)) else { log("the host did not dial"); return }
                s = FrameSocket(fd: fd); answer = try greet(); dialed = true
            }
            switch answer {
            case .welcome: break
            case .response(let r): log("host refused: \(r.error?.description ?? "?")"); return
            default: return
            }
            inbox?.shut()
            log(dialed ? "connected, dialed by the host" : "connected")
            delay = retry.lowerBound
            s.setReceiveTimeout(seconds: timeout)
            set(s); defer { set(nil) }
            while let message = try s.receiveMessage() {
                switch message {
                case .ping: try s.send(.pong)
                case .request(let r): work.async { [s] in self.answer(r, s) }
                default: break
                }
            }
            log("host closed the link")
        } catch { log("link lost: \(error)") }
    }

    private func set(_ s: FrameSocket?) { lock.lock(); socket = s; lock.unlock() }

    /// Lost while there is no link; the host tells its clients about the gap.
    public func send(_ event: GuestEvent) {
        lock.lock(); let s = socket; lock.unlock()
        guard let s else { return }
        events.async { try? s.send(.event(event)) }
    }

    private func answer(_ r: Request, _ s: FrameSocket) {
        let response: Response
        if let handler = handlers[r.method] {
            do { response = Response(id: r.id, result: try handler(r.params)) } catch let e as ViyError { response = Response(id: r.id, error: e) }
            catch let e as DecodingError { response = Response(id: r.id, error: ViyError(.badRequest, "Bad parameters for \(r.method): \(e)")) }
            catch { response = Response(id: r.id, error: ViyError(.internalError, "\(error)")) }
        } else { response = Response(id: r.id, error: ViyError(.badRequest, "The guest tools don't know \(r.method).", hint: "Update them: viy tools update <vm>, or from the disk image build/ViyGuestTools.img")) }
        do { try s.send(.response(response)) } catch is FrameError {
            try? s.send(.response(Response(id: r.id, error: ViyError(.internalError, "The answer to \(r.method) is too large."))))
        } catch { s.shutdown() }
    }

    /// A vsock connection to the runner.
    public static func dialHost(port: UInt32 = guestPort) -> Int32? {
        let fd = Darwin.socket(AF_VSOCK, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var a = sockaddr_vm()
        a.svm_len = UInt8(MemoryLayout<sockaddr_vm>.size); a.svm_family = sa_family_t(AF_VSOCK); a.svm_port = port; a.svm_cid = 2
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_vm>.size)) } }
        if r != 0 { close(fd); return nil }
        return fd
    }
}
