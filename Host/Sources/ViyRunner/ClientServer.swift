import Foundation
import ViyProtocol

#if DEBUG
extension FrameSocket {
    /// For checking that no secret ever goes to the guest tools or to a client: writes both directions into the folder in VIY_RECORD.
    func record(_ who: String) {
        guard let folder = ProcessInfo.processInfo.environment["VIY_RECORD"],
              let sent = fopen("\(folder)/\(who).sent", "a"), let received = fopen("\(folder)/\(who).received", "a") else { return }
        nonisolated(unsafe) let files = (sent, received)
        tap = { data, out in
            let file = out ? files.0 : files.1
            _ = data.withUnsafeBytes { fwrite($0.baseAddress, 1, data.count, file) }; fflush(file)
        }
    }
}
#endif

struct Reply: Sendable {
    var result: JSONValue
    var data: Data?
    init(_ result: JSONValue = .object([:]), data: Data? = nil) { self.result = result; self.data = data }
}

/// Serves MCP and CLI clients over the VM's Unix socket. Each client has a reading thread; answers may come out of order.
final class ClientServer: Sendable {
    typealias Handler = @Sendable (Request, Hello) async throws -> Reply
    private let listener: Int32
    private let path: String

    init(path: String, handler: @escaping Handler) throws {
        self.path = path
        let listener = try UnixSocket.listen(path)
        self.listener = listener
        Thread.detachNewThread {
            while let socket = UnixSocket.accept(listener) { Thread.detachNewThread { Self.serve(socket, handler) } }
        }
    }

    func close() { unlink(path); Darwin.close(listener) }

    private static func serve(_ socket: FrameSocket, _ handler: @escaping Handler) {
        var client: Hello?
        #if DEBUG
        socket.record("client")
        #endif
        do {
            while let message = try socket.receiveMessage() {
                switch (message, client) {
                case (.hello(let hello), nil):
                    do { try socket.send(.welcome(try handshake(hello))) } catch let e as ViyError {
                        try socket.send(.response(Response(id: 0, error: e))); return
                    }
                    client = hello
                case (.request(let request), let hello?):
                    Task { await answer(request, hello, socket, handler) }
                case (.ping, _?): try socket.send(.pong)
                default: throw ViyError(.badRequest, "Unexpected message.")
                }
            }
        } catch {
            // A client that breaks the protocol loses its connection; the VM goes on.
            log("client dropped: \(error)")
            socket.shutdown()
        }
    }

    /// Tells the client that waits for the present answer that it will still come: each message starts its patience anew. False when the client is gone.
    @TaskLocal static var ping: @Sendable () -> Bool = { true }

    private static func answer(_ request: Request, _ client: Hello, _ socket: FrameSocket, _ handler: Handler) async {
        do {
            var reply = try await $ping.withValue({ (try? socket.send(.ping)) != nil }) { try await handler(request, client) }
            var frames: [Frame] = []
            if let data = reply.data {
                let stream = UInt32(truncatingIfNeeded: request.id)
                guard case .object(var o) = reply.result else { throw ViyError(.internalError, "A stream needs an object.") }
                o["stream"] = .int(Int64(stream)); reply.result = .object(o)
                frames = Frame.chunks(data, stream: stream)
            }
            try socket.send([Message.response(Response(id: request.id, result: reply.result)).frame()] + frames)
        } catch let e as FrameSocket.Failure { log("client left: errno \(e.errno)") } catch {
            let e: ViyError = switch error {
            case let e as ViyError: e
            case let e as DecodingError: ViyError(.badRequest, "Bad parameters for \(request.method): \(describe(e))")
            default: ViyError(.internalError, "\(error)")
            }
            try? socket.send(.response(Response(id: request.id, error: e)))
        }
    }

    static func describe(_ e: DecodingError) -> String {
        func at(_ c: DecodingError.Context) -> String { c.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".") }
        return switch e {
        case .keyNotFound(let k, let c): "\"\(k.stringValue)\" is missing" + (at(c).isEmpty ? "" : " in \(at(c))")
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): "\(at(c)): \(c.debugDescription)"
        @unknown default: "\(e)"
        }
    }
}
