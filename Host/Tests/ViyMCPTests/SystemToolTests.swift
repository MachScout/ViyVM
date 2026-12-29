import Foundation
import MCP
import Testing
import ViyCore
import ViyProtocol
@testable import ViyMCP

@Suite struct SystemToolTests {
    private func arguments(_ a: [String: Value]) -> ToolCalls.Arguments { .init(a) }
    private let info = SystemMarkInfo(name: "clean", date: Date(), files: 41_000, seconds: 3.2)
    private func text(_ c: [Tool.Content]?) -> String { if case .text(let t, _, _)? = c?.first { t } else { "" } }

    @Test func aMarkAndWhatChangedSince() throws {
        var asked: [(String, Double)] = []
        let mark = try SystemTools.answer("vm_system_changes", arguments(["vm": "v", "action": "mark", "name": "clean"])) { m, p, s in
            asked.append((m, s)); #expect((try p.decode() as SystemMarkRequest).name == "clean")
            return try JSONValue(encoding: SystemMarkAnswer(mark: info, unknown: [SystemUnknown(.permissions, "closed")], dropped: []))
        }
        #expect(text(mark).contains("clean") && text(mark).contains("closed"))
        var request: SystemChangesRequest?
        func changes(_ a: [String: Value]) throws -> String {
            text(try SystemTools.answer("vm_system_changes", arguments(a)) { m, p, s in
                asked.append((m, s)); request = try p.decode()
                return try JSONValue(encoding: SystemChanges(mark: info, changes: (0..<60).map { SystemChange(.added, .files, "/opt/\($0)") }))
            })
        }
        #expect(try changes(["vm": "v", "action": "changes"]).contains("… and 35 more of these") && request == SystemChangesRequest())
        // Whoever asks for one folder wants to see it.
        #expect(try !changes(["vm": "v", "action": "changes", "inside": "/opt"]).contains("more of these") && request?.inside == "/opt")
        #expect(asked.map(\.0) == ["vm.system_mark", "vm.system_changes", "vm.system_changes"] && asked.allSatisfy { $0.1 > SystemMarkRequest.limit })
    }

    @Test func otherToolsAndWrongWords() throws {
        let never: (String, JSONValue, Double) throws -> JSONValue = { _, _, _ in Issue.record("asked"); return .null }
        #expect(try SystemTools.answer("vm_list", arguments([:]), never) == nil)
        for a: [String: Value] in [["vm": "v"], ["vm": "v", "action": "undo"], ["vm": "v", "action": "mark", "inside": "/opt"]] { #expect(throws: ViyError.self) { try SystemTools.answer("vm_system_changes", arguments(a), never) } }
    }
}
