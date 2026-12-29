import Foundation
import MCP
import Testing
@testable import ViyCore
import ViyProtocol
@testable import ViyMCP

@Suite struct DebugToolTests {
    @Test func whatIsWrongIsSaidBeforeThePersonIsAsked() throws {
        func why(_ a: [String: Value]) -> String { do { let a = ToolCalls.Arguments(a); return try DebugTools.check(a.need("project"), a) } catch { return (error as? ViyError)?.message ?? "\(error)" } }
        #expect(why(["project": "My.xcodeproj", "scheme": "S"]).contains("whole path") && why(["project": "/none/My.xcodeproj", "scheme": "S"]).contains("There is no"))
        let p = FileManager.default.temporaryDirectory.appending(path: "viy-\(UUID().uuidString)"), project = p.appending(path: "My.xcodeproj")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: p) }
        // The path of the project itself, without links.
        #expect(why(["project": .string(p.path), "scheme": "S"]) == project.resolvingSymlinksInPath().path || why(["project": .string(p.path), "scheme": "S"]) == "/private" + project.path)
        #expect(why(["project": .string(p.path), "scheme": "S", "wait": 601]).contains("0 to 600") && why(["project": .string(p.path)]).contains("scheme is missing"))
        #expect(why(["project": .string(p.path), "scheme": "S", "timeout": 0]).contains("1 to 86400") && why(["project": .string(p.path), "scheme": "S", "environment": ["-S": "x"]]).contains("no name of a variable"))
    }

    @Test func secretsStayOutOfTheJournal() {
        let e = ToolCalls.entry("vm_debug_run", .init(["vm": "v", "project": "/p", "scheme": "S", "arguments": ["k"], "environment": ["TOKEN": "x"]]), .init(content: []), client: "mcp-1", began: Date())
        #expect(e.params == .object(["project": .string("/p"), "scheme": .string("S")]) && e.vm == "v")
    }

    @Test func theEndIsToldWithTheOutput() {
        let s = DebugRun.State(command: CommandState(id: "c1-a", running: false, seconds: 2, status: 133, output: "hello\n", errors: "bad\n"), signal: 5, crash: .init(cause: "EXC", report: "/r", thread: nil, stack: ["0  My  f"]))
        #expect(DebugTools.text(s) == "c1-a crashed with SIGTRAP after 2.0 s\nEXC\nreport in the VM: /r\nthread that crashed:\n  0  My  f\noutput:\nhello\nerrors:\nbad")
    }

    @Test func otherToolsAreNotFromHere() throws {
        #expect(try DebugTools.answer("vm_exec", .init([:])) { _, _, _ in .null } == nil)
        #expect(throws: ViyError.self) { try DebugTools.answer("vm_debug_wait", .init(["vm": "v", "id": "c9-none"])) { _, _, _ in .null } }
    }
}
