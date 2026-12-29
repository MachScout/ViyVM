import ViyGuestCore
import ViyProtocol

/// A part of the daemon with a file of its own: its requests, and what the host is told that it can.
struct Part {
    var can: [Capability] = []
    var handlers: [String: HostLink.Handler] = [:]

    static let all = [SystemState.part, Conditions.part]
    static func handlers(with own: [String: HostLink.Handler]) -> [String: HostLink.Handler] { all.reduce(own) { $0.merging($1.handlers) { a, _ in a } } }
}
