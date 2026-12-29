import Foundation
import Testing
import ViyProtocol

/// The network of the machine. Needs `network: true` in `.vm(…)`. All rules go away before the next test.
public struct Network: Sendable {
    let vm: VM

    public struct Rule: Sendable {
        let change: @Sendable (inout NetworkChange) -> Void
        /// A slow or bad network, such as `.slow` or `.threeG`.
        public static func preset(_ p: NetworkPreset) -> Rule { .init { $0.preset = p } }
        public static let offline = Rule { $0.offline = true }
        public static let online = Rule { $0.offline = false }
        /// Milliseconds each way.
        public static func delay(_ ms: Double) -> Rule { .init { $0.delay = ms } }
        /// Percent of the packets each way.
        public static func loss(_ percent: Double) -> Rule { .init { $0.loss = percent } }
        /// Kilobits a second; 0 is no limit.
        public static func bandwidth(down: Int? = nil, up: Int? = nil) -> Rule { .init { c in if let down { c.down = down }; if let up { c.up = up } } }
    }
    public enum Block: Sendable { case drop, refuse }
    public enum Answer: Sendable { case notFound, refused, none, addresses([String]) }

    public func set(_ rules: Rule..., sourceLocation: SourceLocation = #_sourceLocation) async throws { try await change(sourceLocation) { c in rules.forEach { $0.change(&c) } } }

    /// A server that can't be reached: `api.example.com`, `*.example.com`, an address or a network such as 10.0.0.0/8.
    public func block(_ host: String, port: Int? = nil, how: Block = .refuse, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await change(sourceLocation) { $0.block = [BlockRule(host: host, port: port, how: how == .drop ? .drop : .refuse)] }
    }
    /// Another answer of DNS for this name.
    public func dns(_ name: String, _ answer: Answer, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let rule = switch answer {
        case .notFound: DNSRule(name: name, answer: .notFound)
        case .refused: DNSRule(name: name, answer: .refused)
        case .none: DNSRule(name: name, answer: .none)
        case .addresses(let a): DNSRule(name: name, answer: .addresses, addresses: a)
        }
        try await change(sourceLocation) { $0.dns = [rule] }
    }
    /// Takes the rules for these servers and names away.
    public func allow(_ hosts: String..., sourceLocation: SourceLocation = #_sourceLocation) async throws { try await change(sourceLocation) { $0.remove = hosts } }
    /// An ordinary network again.
    public func reset(sourceLocation: SourceLocation = #_sourceLocation) async throws { try await change(sourceLocation) { $0.reset = true } }

    private func change(_ place: SourceLocation, _ make: (inout NetworkChange) -> Void) async throws {
        var c = NetworkChange()
        make(&c)
        try await located(place) { [c] in await vm.mark(); _ = try await vm.runner.call("vm.net_set", c) }
    }

    /// The latest connections, of one server or of all.
    public func connections(to host: String? = nil, sourceLocation: SourceLocation = #_sourceLocation) async throws -> [NetworkConnection] { try await log(.connections, host, sourceLocation).connections }
    /// The latest questions to DNS.
    public func lookups(of name: String? = nil, sourceLocation: SourceLocation = #_sourceLocation) async throws -> [NetworkLookup] { try await log(.lookups, name, sourceLocation).lookups }
    private func log(_ kind: NetworkLogRequest.Kind, _ host: String?, _ place: SourceLocation) async throws -> NetworkLogPage {
        try await located(place) { try await vm.runner.call("vm.net_log", NetworkLogRequest(kind: kind, host: host, limit: 500)).decode() }
    }
}

extension VM {
    public var network: Network { Network(vm: self) }
}
