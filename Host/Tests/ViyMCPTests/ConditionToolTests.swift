import MCP
import Testing
import ViyCore
import ViyProtocol
@testable import ViyMCP

@Suite struct ConditionToolTests {
    private func answer(_ a: [String: Value], _ r: ConditionResult = .init(state: .init())) throws -> (method: String, params: JSONValue, seconds: Double, text: String) {
        var asked: (String, JSONValue, Double)?
        let out = try ConditionTools.answer("vm_conditions", .init(a)) { asked = ($0, $1, $2); return try JSONValue(encoding: r) }
        let (m, p, s) = try #require(asked)
        guard case .text(let t, _, _)? = out?.first else { throw ViyError(.internalError, "no text") }
        return (m, p, s, t)
    }

    @Test func withoutConditionsItOnlyReads() throws {
        var s = ConditionState()
        s.language = "uk-UA"; s.changed = [.language]
        let r = try answer(["vm": "v"], .init(state: s))
        #expect(r.method == "vm.conditions" && r.text.hasPrefix("language") && r.text.hasSuffix("uk-UA  (changed)"))
    }

    @Test func wordsOfTheToolAreThoseOfTheChange() throws {
        let r = try answer(["vm": "v", "language": "uk", "freeSpace": "500MB", "lessMotion": true, "restart": true, "time": "+30d"], .init(steps: [.init(.language, .set, value: "uk-UA", effect: .newApps), .init(.accent, .failed, problem: "no")], state: .init()))
        #expect(try r.method == "vm.conditions_set" && r.params.decode() == ConditionChange(language: "uk", time: "+30d", freeSpace: ByteSize(500_000_000), lessMotion: true, restart: true))
        #expect(r.seconds > 240 && r.text.contains("start from now on") && r.text.contains("accent: FAILED, no"))
        // Every one that there is can be said, and nothing else.
        let schema = try #require(ConditionTools.all[0].inputSchema.objectValue?["properties"]?.objectValue)
        #expect(Set(schema.keys) == Set(ConditionName.allCases.map(\.rawValue) + ["vm", "reset", "restart"]))
    }

    @Test func nothingToTakeBackIsTold() throws { #expect(try answer(["vm": "v", "reset": true]).method == "vm.conditions_set") }

    @Test func nonsenseDoesNotReachTheMachine() throws {
        let never: (String, JSONValue, Double) throws -> JSONValue = { _, _, _ in Issue.record("asked"); return .null }
        for bad: [String: Value] in [["language": "ukrainian!"], ["time": "tomorrow"], ["freeSpace": "10MB"], ["freeSpace": "much"], ["appearance": "gray"]] {
            #expect(throws: (any Error).self) { try ConditionTools.answer("vm_conditions", .init(bad.merging(["vm": "v"]) { a, _ in a }), never) }
        }
        #expect(throws: ViyError.self) { try ConditionTools.answer("vm_conditions", .init([:]), never) }
        #expect(try ConditionTools.answer("vm_list", .init([:]), never) == nil)
    }
}
