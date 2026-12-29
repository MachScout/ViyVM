import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

@Suite struct SystemMethodsTests {
    @Test func theGuestDoesTheWork() throws {
        let new = Hello(role: .root, version: "2", capabilities: [.exec, .systemChanges]), old = Hello(role: .root, version: "1", capabilities: [.exec])
        let mark = try SystemMethods.plan(Request(id: 1, method: "vm.system_mark", params: JSONValue(encoding: SystemMarkRequest(name: "clean"))), new)
        let asked: SystemMarkRequest = try mark.1.decode(), further: SystemChangesRequest
        #expect(mark.0 == "system.mark" && asked.name == "clean" && mark.2 > SystemMarkRequest.limit && mark.2 < SystemMarkRequest.patience)
        let r = SystemChangesRequest(mark: "clean", all: true, inside: "/opt", next: "a-1"), changes = try SystemMethods.plan(Request(id: 1, method: "vm.system_changes", params: JSONValue(encoding: r)), new)
        further = try changes.1.decode()
        #expect(changes.0 == "system.changes" && further == r)
        let list = Request(id: 1, method: "vm.system_marks", params: .object([:]))
        #expect(try SystemMethods.plan(list, new).0 == "system.marks")
        #expect { try SystemMethods.plan(list, old) } throws: { ($0 as? ViyError)?.code == .toolsOutdated && ($0 as? ViyError)?.hint?.contains("viy tools update") == true }
        #expect(throws: ViyError.self) { try SystemMethods.plan(list, nil) }
        // A person at the VM is not disturbed by any of them.
        #expect(SystemMethods.acts.values.allSatisfy { !$0 })
    }
}
