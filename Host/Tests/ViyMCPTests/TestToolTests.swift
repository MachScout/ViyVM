import Foundation
import MCP
import Testing
import ViyCore
import ViyProtocol
@testable import ViyMCP

@Suite struct TestToolTests {
    private func answer(_ a: [String: Value], _ entries: [JournalEntry]? = nil, asked: (String) -> Void = { _ in }) throws -> [String] {
        let hit = JournalHit(action: 1, role: "Button", id: "go", way: .id, app: "com.example.Probe", appName: "Probe", window: .init(id: "main"))
        let click = JournalEntry(time: 1, client: "mcp-1", action: "vm.input", params: try JSONValue(encoding: ["actions": [InputAction.click(x: 1, y: 2)]]), result: .object([:]), hits: [hit])
        return try (TestTools.answer("vm_make_test", .init(["vm": "v", "name": "goes on"].merging(a) { $1 })) { method, p, _ in
            asked(method)
            switch method {
            case "vm.journal": return try JSONValue(encoding: JournalPage(head: JournalHead(.vm, viy: "0", vm: "v", image: "sequoia"), entries: entries ?? [click], you: "mcp-1"))
            case "vm.exec": return try JSONValue(encoding: ExecResult(status: 0, output: "Hello", errors: ""))
            default: throw ViyError(.badRequest, method)
            }
        } ?? []).compactMap { if case .text(let t, _, _) = $0 { t } else { nil } }
    }

    @Test func theTestComesInTheAnswerOrInAFile() throws {
        let expect: Value = [["command": "cat a", "output": "Hello"]]
        let all = try answer(["expect": expect])
        #expect(all.count == 2 && all[0].contains(#"window(id: "main").button(id: "go").click()"#) && all[0].contains(#"vm.expect(run: "cat a", output: "Hello")"#) && all[1] == "1 step, 1 expectation.")
        let file = FileManager.default.temporaryDirectory.appending(path: "made-\(UUID().uuidString).swift"); defer { try? FileManager.default.removeItem(at: file) }
        let short = try answer(["expect": expect, "file": .string(file.path)])
        #expect(short == ["Wrote \(file.path).\n1 step, 1 expectation."])
        #expect(try String(contentsOf: file, encoding: .utf8) == all[0])
    }

    @Test func aTestThatProvesNothingSaysSo() throws {
        let all = try answer(["expect": []])
        #expect(all[0].contains("It checks nothing yet") && all[1].contains("checks nothing yet"))
    }

    @Test func whatIsNotSoMakesNoFile() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "made-\(UUID().uuidString).swift")
        #expect(throws: ViyError.self) { try answer(["expect": [["command": "cat a", "output": "Bye"]], "file": .string(file.path)]) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(throws: ViyError.self) { try answer(["expect": [], "file": "made.swift"], asked: { _ in Issue.record("asked") }) }
    }

    @Test func itIsAToolAndAsksForExpectations() throws {
        #expect(try TestTools.answer("vm_list", .init([:])) { _, _, _ in .null } == nil)
        let tool = try #require(ToolList.all.first { $0.name == "vm_make_test" })
        #expect(tool.inputSchema.objectValue?["required"]?.arrayValue?.contains("expect") == true && tool.description?.contains("expect") == true)
    }
}
