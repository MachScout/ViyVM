import Foundation
import ViyProtocol

extension BlockRule {
    public var line: String { "block \(host)" + (port.map { " port \($0)" } ?? "") + (how == .drop ? "  in silence" : "") }
}
extension DNSRule {
    public var line: String { "dns \(name)  \(answer == .addresses ? (addresses ?? []).joined(separator: " ") : answer.rawValue)" }
}

extension NetworkStatus {
    public var lines: [String] {
        var out = [rules.summary] + rules.block.map { "  \($0.line)" } + rules.dns.map { "  \($0.line)" }
        out.append("\(open) open connections, \(lookups) DNS questions so far")
        if let c = capture { out.append("recording packets into \(c.path): \(c.packets), \(c.bytes / 1024) KB" + (c.full == true ? ", full" : "")) }
        if oldTools == true { out.append("the guest tools are too old to name applications; update them with: viy tools update <vm>") }
        if overflow > 0 { out.append("\(overflow) packets were lost because this Mac was too slow, not by a rule") }
        return out
    }
}

private func time(_ d: Date) -> String { d.formatted(.iso8601.time(includingFractionalSeconds: true)) }

extension NetworkConnection {
    public var line: String {
        let server = host.map { "\($0) (\(address))" } ?? address
        var out = "\(time(began))  c\(id)  \(proto) \(server) port \(port)  \(state.rawValue)  \(String(format: "%.1f", seconds)) s"
        if let connect { out += "  answered in \(Int(connect.rounded())) ms" }
        return out + "  sent \(sent) received \(received)  \(app?.name ?? "application unknown")"
    }
}
extension NetworkLookup {
    /// The addresses. The names on the way to them say little, so they count only when there is nothing else.
    public var told: [String] {
        let numbers = answers.filter { $0.contains(":") || $0.allSatisfy { $0.isNumber || $0 == "." } }
        return numbers.isEmpty ? answers : numbers
    }
    public var line: String {
        "\(time(began))  d\(id)  dns \(type) \(name)  \(result)" + (told.isEmpty ? "" : "  \(told.joined(separator: " "))") + (took.map { "  \(Int($0.rounded())) ms" } ?? "") + (byRule ? "  by a rule" : "")
    }
}

extension NetworkLogPage {
    /// In the order in which things began.
    public var lines: [String] {
        let all = connections.map { ($0.id, $0.line) } + lookups.map { ($0.id, $0.line) }
        var out = all.sorted { $0.0 < $1.0 }.map(\.1)
        if gap == true { out.insert("some of what came before is no longer in the log", at: 0) }
        if remaining > 0 { out.append("\(remaining) more") }
        return out
    }
}
