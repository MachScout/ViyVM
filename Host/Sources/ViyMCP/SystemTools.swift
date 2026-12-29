import MCP
import ViyProtocol

/// What an installer or anything else changed in the system.
enum SystemTools: ToolFile {
    /// Lines for each part of the system. More of them are rarely worth their price; `inside` gives the rest of the files.
    static let shown = 25, files = 200

    static let all: [Tool] = [
        Tool(name: "vm_system_changes", description: """
             What an installer, an application or a removal changed in the system: files, services, background items, extensions, packages, permissions, users, certificates, network, ports. \
             Call it with action mark before, and with action changes after. Both take a few seconds. Files that belong together are one line. \
             For a removal compare with the mark from before the installation: what is left is told as added.
             """,
             inputSchema: Schema.object([
                 "vm": Schema.string("Name of the VM"),
                 "action": Schema.one(["mark", "changes"], "mark remembers how the system is now"),
                 "name": Schema.string("Name of the mark, when you need several"),
                 "inside": Schema.string("With changes: list the files in this folder of the VM one by one"),
             ], required: ["vm", "action"])),
    ]

    static func answer(_ name: String, _ a: ToolCalls.Arguments, _ call: (String, JSONValue, Double) throws -> JSONValue) throws -> [Tool.Content]? {
        guard name == "vm_system_changes" else { return nil }
        let mark = a["name"]?.string, inside = a["inside"]?.string
        switch try a.need("action") {
        case "mark":
            guard inside == nil else { throw ViyError(.badRequest, "inside belongs to action changes.") }
            let out: SystemMarkAnswer = try call("vm.system_mark", JSONValue(encoding: SystemMarkRequest(name: mark)), SystemMarkRequest.patience).decode()
            return [.text(out.lines.joined(separator: "\n"))]
        case "changes":
            let out: SystemChanges = try call("vm.system_changes", JSONValue(encoding: SystemChangesRequest(mark: mark, inside: inside)), SystemMarkRequest.patience).decode()
            return [.text(out.lines(most: inside == nil ? shown : files).joined(separator: "\n"))]
        case let word: throw ViyError(.badRequest, "There is no action \"\(word)\".", hint: "Actions: mark, changes")
        }
    }
}
