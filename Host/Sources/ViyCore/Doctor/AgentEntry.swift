import Foundation
import ViyProtocol

/// How the configuration of an agent starts `viy mcp`. Only the entry `viy` is taken out of these files, and of it only what is here:
/// its environment and everything else in the file may be private.
struct AgentEntry: Equatable, Sendable {
    var command: String?
    var arguments: [String]
    /// Only in the folder of one project.
    var inProject = false

    /// Claude Code: `.claude.json`, for all projects and for single ones. Nil when the file can't be read.
    static func claude(_ data: Data) -> [AgentEntry]? {
        guard let all = try? JSONDecoder().decode(JSONValue.self, from: data), case .object = all else { return nil }
        func entry(_ v: JSONValue?, _ inProject: Bool) -> AgentEntry? {
            guard let e = v?["mcpServers"]?["viy"], case .object = e else { return nil }
            var words: [String] = []
            if case .array(let a)? = e["args"] { words = a.compactMap(\.string) }
            return AgentEntry(command: e["command"]?.string, arguments: words, inProject: inProject)
        }
        var projects: [AgentEntry] = []
        if case .object(let p)? = all["projects"] { projects = p.sorted { $0.key < $1.key }.compactMap { entry($0.value, true) } }
        return (entry(all, false).map { [$0] } ?? []) + projects
    }

    /// Codex: `config.toml`. This reads only the table of `viy`, with a command on one line, as `codex mcp add` writes it.
    static func codex(_ text: String) -> [AgentEntry] {
        var inside = false, found: AgentEntry?, list: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if list == nil, line.hasPrefix("[") {
                inside = line.firstMatch(of: /^\[\s*mcp_servers\s*\.\s*["']?viy["']?\s*\]/) != nil
                if inside { found = AgentEntry(command: nil, arguments: []) }
                continue
            }
            guard inside, !line.hasPrefix("#") else { continue }
            if let open = list { list = open + " " + line } else if let m = line.firstMatch(of: /^command\s*=\s*(.*)$/) { found?.command = strings(String(m.1)).first } else if let m = line.firstMatch(of: /^args\s*=\s*(\[.*)$/) { list = String(m.1) }
            if let whole = list, whole.replacing(/"(\\.|[^"\\])*"|'[^']*'/, with: "").contains("]") { found?.arguments = strings(whole); list = nil }
        }
        return found.map { [$0] } ?? []
    }

    /// The strings of a line of TOML, in double or single quotes.
    private static func strings(_ s: String) -> [String] {
        s.matches(of: /"((?:\\.|[^"\\])*)"|'([^']*)'/).map { m in
            m.2.map(String.init) ?? String(m.1 ?? "").replacing(#"\""#, with: "\"").replacing(#"\\"#, with: "\\")
        }
    }
}
