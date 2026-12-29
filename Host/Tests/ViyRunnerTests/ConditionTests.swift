import Foundation
import Testing
import ViyProtocol
@testable import ViyRunner

@Suite struct ConditionMethodTests {
    private func hello(_ can: [Capability]) -> Hello { Hello(role: .root, version: "0.1.0", os: "15.6", capabilities: can) }

    @Test func readingIsLookingAndSettingIsActing() {
        func acts(_ m: String) -> Bool { Control.acts(Request(id: 1, method: m, params: .object([:]))) }
        #expect(!acts("vm.conditions") && acts("vm.conditions_set"))
    }

    @Test func olderToolsAreTold() throws {
        try ConditionMethods.need(hello([.exec, .conditions]))
        do { try ConditionMethods.need(hello([.exec])); Issue.record("taken") } catch let e as ViyError {
            #expect(e.code == .toolsOutdated && e.message.contains("0.1.0") && e.hint == "Update them: viy tools update <vm>")
        }
        #expect(throws: ViyError.self) { try ConditionMethods.need(nil) }
        // They would answer as if all were done.
        #expect { try ConditionMethods.need(hello([.conditions]), for: .init(textCorrections: false)) } throws: { ($0 as? ViyError)?.message.contains("don't know text corrections") == true }
        try ConditionMethods.need(hello([.conditions]), for: .init(appearance: .dark)); try ConditionMethods.need(hello([.conditions, .textCorrections]), for: .init(textCorrections: false))
    }

    /// A restart or another look in the middle of a way through System Settings would spoil it.
    @Test @MainActor func notWhileAPermissionIsGiven() throws {
        PermissionMethods.running = "Full Disk Access of a.b"; defer { PermissionMethods.running = nil }
        #expect(throws: ViyError.self) { try PermissionMethods.refuse("vm.conditions_set") }
        try PermissionMethods.refuse("vm.conditions")
    }
}
