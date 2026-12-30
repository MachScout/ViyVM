import Foundation
import ViyProtocol

/// A connection to the runner of one VM. Calls block and go one at a time.
public final class VMClient: @unchecked Sendable {
    private let socket: FrameSocket
    private let lock = NSLock()
    private var nextID: UInt64 = 1
    /// Set for a VM on another Mac.
    let link: SSHLink?
    /// Asked right before a file of this Mac is opened for a VM on another one: throws when its path leads somewhere else than it was allowed for.
    public var still: @Sendable () throws -> Void = {}

    /// Who runs a command; one that came from another Mac says who asked there.
    public static let ownName = ProcessInfo.processInfo.environment["VIY_CLIENT"].flatMap { $0.isEmpty ? nil : $0 } ?? "cli-\(getpid())"

    public init(home: Home, vm: String, clientId: String = ownName) throws {
        _ = try home.open(.vms, vm)
        guard let s = try UnixSocket.connect(home.socketURL(vm).path) else {
            let now = home.state(vm)
            if let e = now.error { throw e }
            throw ViyError(.vmNotRunning, "\"\(vm)\" is not running.", hint: "Run: viy start \(vm)")
        }
        socket = s; link = nil
        try Self.greet(s, clientId)
    }

    /// The runner of a VM on another Mac, over a forwarded socket. Paths in requests are of this Mac: see `FarFiles`.
    public init(mac: Mac, vm: String, clientId: String = ownName) throws {
        try Home.check(name: vm)
        let link = SSHLink(mac, client: clientId)
        // Nobody may answer behind the socket of the last time.
        if let known = link.knownSocket(vm), let s = try UnixSocket.connect(known) {
            do { try Self.greet(s, clientId); socket = s; self.link = link; return } catch let e as ViyError where [.vmFailed, .timeout].contains(e.code) {}
        }
        guard let s = try UnixSocket.connect(link.socket(vm)) else { throw link.lost() }
        try Self.greet(s, clientId)
        socket = s; self.link = link
    }

    private static func greet(_ socket: FrameSocket, _ clientId: String) throws {
        socket.setReceiveTimeout(seconds: 5)
        switch try explained({ try socket.send(.hello(Hello(role: .client, version: viyVersion, clientId: clientId))); return try socket.receiveMessage() }) {
        case .welcome: break
        case .response(let r): throw r.error ?? ViyError(.internalError, "Unexpected answer from the runner.")
        default: throw ViyError(.vmFailed, "The runner closed the connection.")
        }
    }

    @discardableResult
    public func call(_ method: String, _ params: JSONValue = .object([:]), timeout: Double = 30) throws -> (result: JSONValue, data: Data?) {
        guard let link else { return try ask(method, params, timeout) }
        do { return try link.withFiles(method, params, still: still) { try ask(method, $0, timeout) } } catch let e as ViyError where e.code == .vmFailed {
            // The runner may have ended, or the connection to that Mac.
            throw link.isOpen() ? e : link.lost()
        }
    }

    private func ask(_ method: String, _ params: JSONValue, _ timeout: Double) throws -> (result: JSONValue, data: Data?) {
        lock.lock(); defer { lock.unlock() }
        let id = nextID; nextID += 1
        socket.setReceiveTimeout(seconds: timeout)
        return try Self.explained {
            try socket.send(.request(Request(id: id, method: method, params: params)))
            while let message = try socket.receiveMessage() {
                guard case .response(let r) = message, r.id == id else { continue }
                if let e = r.error { throw e.withOlderRunner }
                let result = r.result ?? .null
                guard let stream = result["stream"]?.int else { return (result, nil) }
                return (result, try receiveStream(UInt32(stream)))
            }
            throw ViyError(.vmFailed, "The runner closed the connection.")
        }
    }

    @discardableResult
    public func call(_ method: String, _ params: some Encodable, timeout: Double = 30) throws -> (result: JSONValue, data: Data?) {
        try call(method, JSONValue(encoding: params), timeout: timeout)
    }

    private func receiveStream(_ id: UInt32) throws -> Data {
        var data = Data()
        while let frame = try socket.receive() {
            guard case .chunk(id, let part) = frame else { throw ViyError(.internalError, "Unexpected data from the runner.") }
            if part.isEmpty { return data }
            data += part
        }
        throw ViyError(.vmFailed, "The runner closed the connection.")
    }

    private static func explained<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as FrameSocket.Failure {
            if e.timedOut { throw ViyError(.timeout, "The runner did not answer in time.") }
            throw ViyError(.vmFailed, "Lost the runner: \(String(cString: strerror(e.errno))).")
        }
    }
}

public let viyVersion = "0.1.1"
