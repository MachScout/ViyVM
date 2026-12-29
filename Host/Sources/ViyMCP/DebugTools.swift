import Foundation
import MCP
import ViyCore
import ViyProtocol

/// Builds of Xcode projects of this Mac, run in a VM.
enum DebugTools: ToolFile {
    static let all: [Tool] = [
        Tool(name: "vm_debug_run", description: """
             Builds a scheme of an Xcode project on this Mac, copies the application or command line tool into the VM, and starts it there with its output watched. What still runs there from its last run is ended first. \
             Needs nothing from Xcode in the VM. Building runs the scripts of the project on this Mac, so the person is asked unless a rule allows it. \
             When the build fails, the answer has the errors with file and line. Otherwise it is the id of the run, for vm_debug_wait, or with wait how it ended. There are no breakpoints.
             """,
             inputSchema: Schema.object([
                 "vm": Schema.string("Name of the VM; it has to run"), "project": Schema.string("Whole path on this Mac of the .xcodeproj, the .xcworkspace or the folder with it; may start with ~/"),
                 "scheme": Schema.string("Name of the scheme"), "configuration": Schema.string("Debug without it"),
                 "arguments": Schema.list(["type": "string"], "For the program"),
                 "environment": ["type": "object", "description": "Variables for the program, name and value", "additionalProperties": ["type": "string"]],
                 "timeout": Schema.number("End the program after so many seconds, 1 to 86400; no limit without it"),
                 "wait": Schema.number("Wait so many seconds for its end, at most 600; 0 without it"),
             ], required: ["vm", "project", "scheme"]), annotations: [.destructive]),
        Tool(name: "vm_debug_wait", description: """
             Waits for the end of a run of vm_debug_run and tells its output, its exit code, or its crash: the cause, and the thread that crashed with file and line. \
             macOS takes up to a minute to write about a crash, and this waits for that too. To wait for a text in the output, or to end the program, use its id as that of a command in the background.
             """,
             inputSchema: Schema.object([
                 "vm": Schema.string("Name of the VM"), "id": Schema.string("From vm_debug_run"), "timeout": Schema.number("Seconds, 60 without it, at most 600; 0 to look only"),
             ], required: ["vm", "id"]), annotations: [.readOnly]),
    ]

    private static func seconds(_ a: ToolCalls.Arguments, _ key: String, _ usual: Double) throws -> Double {
        let s: Double = try a[key]?.decode() ?? usual
        guard (0...600).contains(s) else { throw ViyError(.badRequest, "\(key) must be 0 to 600 seconds.") }
        return s
    }

    /// Before the person is asked. The answer is the path that they will read.
    static func check(_ project: String, _ a: ToolCalls.Arguments) throws -> String {
        guard project.hasPrefix("/") || project.hasPrefix("~/") else { throw ViyError(.badRequest, "project must be a whole path on this Mac.") }
        _ = try seconds(a, "wait", 0)
        let how = try program(a)
        try DebugRun.check(how.arguments, how.environment, limit: how.limit)
        return try self.project(a).url.path
    }
    private static func program(_ a: ToolCalls.Arguments) throws -> (arguments: [String], environment: [String: String], limit: Double?) { try (a["arguments"]?.decode() ?? [], a["environment"]?.decode() ?? [:], a["timeout"]?.decode()) }
    private static func project(_ a: ToolCalls.Arguments) throws -> XcodeProject { try XcodeProject(a.need("project"), scheme: a.need("scheme"), configuration: a["configuration"]?.string ?? "Debug") }

    /// For the journal: arguments and variables may hold secrets.
    static func told(_ a: ToolCalls.Arguments) -> JSONValue { .object(a.all.filter { ["project", "scheme", "configuration"].contains($0.key) }) }

    static func answer(_ name: String, _ a: ToolCalls.Arguments, _ call: (String, JSONValue, Double) throws -> JSONValue) throws -> [Tool.Content]? {
        switch name {
        case "vm_debug_run":
            let how = try program(a), run = try DebugRun.start(project(a), vm: a.need("vm"), arguments: how.arguments, environment: how.environment, limit: how.limit, call), wait = try seconds(a, "wait", 0)
            let began = "\(run.id) runs \(run.place)"
            guard wait > 0 else { return [.text(began)] }
            return [.text(began), .text(text(try run.wait(wait, call)))]
        case "vm_debug_wait": return try [.text(text(DebugRun.find(a.need("id"), vm: a.need("vm")).wait(seconds(a, "timeout", 60), call)))]
        default: return nil
        }
    }

    static func text(_ s: DebugRun.State) -> String {
        func part(_ title: String, _ t: String) -> [String] { t.isEmpty ? [] : ["\(title):", ToolCalls.short(t).trimmingCharacters(in: .newlines)] }
        return (s.lines + part("output", s.command.output) + part("errors", s.command.errors)).joined(separator: "\n")
    }
}
