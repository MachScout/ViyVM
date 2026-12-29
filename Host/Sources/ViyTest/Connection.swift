import Foundation
import ViyCore
import ViyProtocol

/// Whoever answers for the VM: its runner, or a made-up one in tests of this library.
protocol Runner: Sendable {
    func call(_ method: String, _ params: JSONValue, timeout: Double) async throws -> (result: JSONValue, data: Data?)
}

extension Runner {
    func call(_ method: String, _ params: some Encodable & Sendable, timeout: Double = 30) async throws -> JSONValue {
        try await call(method, JSONValue(encoding: params), timeout: timeout).result
    }
    func call(_ method: String, timeout: Double = 30) async throws -> JSONValue { try await call(method, .object([:]), timeout: timeout).result }
}

/// Calls block, so they have a queue of their own.
final class Connection: Runner, @unchecked Sendable {
    private let home: Home, mac: Mac?, vm: String, id: String
    private let queue: DispatchQueue
    /// Only touched on the queue.
    private var client: VMClient?

    /// `mac` is another one that has the VM.
    init(home: Home, mac: Mac? = nil, vm: String, purpose: String) {
        self.home = home; self.mac = mac; self.vm = vm; id = "test-\(getpid())-\(purpose)"
        queue = DispatchQueue(label: "com.machscout.viyvm.test.\(purpose)", qos: .userInitiated)
    }

    func call(_ method: String, _ params: JSONValue, timeout: Double) async throws -> (result: JSONValue, data: Data?) {
        try await withCheckedThrowingContinuation { c in
            queue.async { c.resume(with: Result { try self.now(method, params, timeout) }) }
        }
    }

    private func now(_ method: String, _ params: JSONValue, _ timeout: Double) throws -> (result: JSONValue, data: Data?) {
        let c = try client ?? mac.map { try VMClient(mac: $0, vm: vm, clientId: id) } ?? VMClient(home: home, vm: vm, clientId: id)
        client = c
        do { return try c.call(method, params, timeout: timeout) } catch let e as ViyError where [.timeout, .vmFailed, .macUnavailable].contains(e.code) {
            // The rest of a late answer must not be taken for the next one.
            client = nil
            throw e
        }
    }
}

/// Runs what blocks on a thread of its own: the shared ones are few.
func blocking<T: Sendable>(_ job: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { c in Thread.detachNewThread { c.resume(with: Result { try job() }) } }
}

func say(_ text: String) { FileHandle.standardError.write(Data("ViyTest: \(text)\n".utf8)) }
