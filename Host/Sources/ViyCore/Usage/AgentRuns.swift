import Foundation
import ViyProtocol

/// One piece of work of an agent. An MCP server lives as long as a conversation and may see several of them.
public struct AgentRun: Sendable {
    /// `mcp-4711`, or `mcp-4711:2` for the second one of a conversation.
    public let name: String
    public let file: JournalFile
    public let entries: [JournalEntry]
    /// When the run before it in the same conversation ended, and whether there is one after it.
    public let after: Double?, isLast: Bool

    public var vms: [String] { var seen = Set<String>(); return entries.compactMap(\.workedOn).filter { seen.insert($0).inserted } }
    public var began: Double { entries.first?.time ?? file.head.began }
    public var ended: Double { entries.map(\.end).max() ?? file.head.began }

    /// Seconds without a call after which it is another piece of work: so long nobody thinks about the next click.
    static let pause = 1800.0
    /// The same when no VM is in use any more, because all of them were stopped or deleted. An agent that goes on with a new VM does it sooner;
    /// a person has to read the report first.
    static let pauseWithoutVM = 120.0

    static func split(_ all: [JournalEntry]) -> [[JournalEntry]] {
        var runs: [[JournalEntry]] = [], used = Set<String>(), end = 0.0
        for e in all.sorted(by: { $0.time < $1.time }) {
            if runs.isEmpty || e.time - end > (used.isEmpty ? pauseWithoutVM : pause) { runs.append([]); used = [] }
            runs[runs.count - 1].append(e)
            end = max(end, e.end)
            guard e.error == nil, let vm = e.workedOn else { continue }
            if ["vm_stop", "vm_delete"].contains(e.action) { used.remove(vm) } else { used.insert(vm) }
        }
        // Who only looked at the list of VMs has not worked in one.
        return runs.filter { $0.contains { $0.workedOn != nil } }
    }

    static func all(_ file: JournalFile) -> [AgentRun] {
        guard file.head.kind == .agent, let entries = try? file.entries() else { return [] }
        let parts = split(entries), agent = file.head.client ?? "?"
        return parts.enumerated().map { n, part in
            AgentRun(name: parts.count == 1 ? agent : "\(agent):\(n + 1)", file: file, entries: part, after: n == 0 ? nil : parts[n - 1].map(\.end).max(), isLast: n == parts.count - 1)
        }
    }

    /// Everything that an agent did in one conversation.
    static func whole(_ file: JournalFile) throws -> AgentRun {
        guard file.head.kind == .agent else { throw ViyError(.badRequest, "\(file.url.lastPathComponent) is the journal of a VM, not of an agent.", hint: "Run: viy usage \(file.head.vm ?? "<vm>")") }
        return AgentRun(name: file.head.client ?? "?", file: file, entries: try file.entries().sorted { $0.time < $1.time }, after: nil, isLast: true)
    }
}

extension Home {
    /// The one that ended last comes first.
    public func agentRuns() -> [AgentRun] { journals().flatMap(AgentRun.all).sorted { $0.ended > $1.ended } }

    /// `name` is a number of the list, a run, an agent for its whole conversation, a VM for the last run in it, or the path of a journal. The last run without it.
    public func agentRun(_ name: String? = nil) throws -> AgentRun {
        if let name, name.contains("/"), FileManager.default.fileExists(atPath: name) { return try .whole(JournalFile(URL(fileURLWithPath: name))) }
        let runs = agentRuns()
        guard let name else {
            guard let last = runs.first else { throw ViyError(.badRequest, "No agent has worked in a VM yet.", hint: "Runs are counted from the journal of viy mcp; it is kept for 30 days.") }
            return last
        }
        if let n = Int(name), n > 0, n <= runs.count { return runs[n - 1] }
        if let run = runs.first(where: { $0.name == name && name.contains(":") }) { return run }
        if let run = runs.first(where: { $0.file.head.client == name }) { return try .whole(run.file) }
        if let run = runs.first(where: { $0.vms.contains(name) }) { return run }
        throw ViyError(.badRequest, "There is no run of an agent \"\(name)\".", hint: "Run: viy usage --list")
    }
}

extension JournalEntry {
    var end: Double { time + seconds }
    /// The VM that a call was for; one that is made is only in its arguments.
    var workedOn: String? { vm ?? (action == "vm_clone" ? params?["name"]?.string : nil) }
}
