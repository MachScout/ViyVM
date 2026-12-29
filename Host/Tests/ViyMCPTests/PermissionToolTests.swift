import MCP
import Testing
import ViyCore
import ViyProtocol
@testable import ViyMCP

@Suite struct PermissionToolTests {
    private func arguments(_ a: [String: Value]) -> ToolCalls.Arguments { .init(a) }

    @Test func theToolAsksTheRunnerAndTellsTheSteps() throws {
        var asked: (method: String, request: PermissionRequest, seconds: Double)?
        let out = try PermissionTools.answer("vm_permission", arguments(["vm": "v", "permission": "accessibility", "app": "a.b", "revoke": true])) { m, p, s in
            asked = (m, try p.decode(), s)
            return try JSONValue(encoding: PermissionResult(permission: .accessibility, name: "Probe", granted: false, changed: true, state: "switched off", steps: ["switch off", "password"], seconds: 8.4))
        }
        #expect(asked?.method == "vm.permission" && asked?.request == .init(permission: .accessibility, app: "a.b", revoke: true) && asked!.seconds > PermissionRequest.limit)
        guard case .text(let t, _, _)? = out?.first else { return #expect(Bool(false)) }
        #expect(t == "Accessibility of Probe is off (switched off)\nsteps: switch off → password; 8 s")
    }

    @Test func otherToolsAndWrongWords() throws {
        let never: (String, JSONValue, Double) throws -> JSONValue = { _, _, _ in Issue.record("asked"); return .null }
        #expect(try PermissionTools.answer("vm_list", arguments([:]), never) == nil)
        #expect(throws: ViyError.self) { try PermissionTools.answer("vm_permission", arguments(["vm": "v", "permission": "camera", "app": "a"]), never) }
        #expect(throws: ViyError.self) { try PermissionTools.answer("vm_permission", arguments(["vm": "v", "permission": "accessibility"]), never) }
    }

    @Test func whatIsSoAlreadyIsToldAsSuch() {
        #expect(PermissionResult(permission: .fullDiskAccess, name: "P", granted: true, changed: false, state: "switched on", steps: [], seconds: 3).lines == ["Nothing to do: Full Disk Access of P is on (switched on)"])
    }
}
