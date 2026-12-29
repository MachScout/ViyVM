import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

@Suite @MainActor struct RunnerJournalTests {
    private func asks(_ m: String, _ p: [String: JSONValue] = [:]) -> Request { Request(id: 1, method: m, params: .object(p)) }

    @Test func whatIsAskedAllTheTimeIsLeftOut() {
        for m in ["vm.state", "vm.events", "vm.changes", "vm.net_log", "debug.person"] { #expect(!RunnerJournal.keeps(asks(m), client: "mcp-1"), "\(m)") }
        for m in ["vm.input", "vm.exec", "vm.screenshot", "vm.elements", "vm.wait_for", "vm.stop", "vm.permission", "vm.record_start"] { #expect(RunnerJournal.keeps(asks(m), client: "mcp-1"), "\(m)") }
        // Tests look ten times a second.
        for m in ["vm.screenshot", "vm.elements"] { #expect(!RunnerJournal.keeps(asks(m), client: "test-1-steps"), "\(m)") }
        for m in ["vm.input", "vm.exec", "vm.stop", "vm.wait_for"] { #expect(RunnerJournal.keeps(asks(m), client: "test-1-steps"), "\(m)") }
        #expect(RunnerJournal.keeps(asks("vm.copy", ["direction": .string("from_vm")]), client: "test-1-steps"))
    }

    @Test func valuesOfAccountsAreNotWritten() throws {
        let home = Home(url: FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString)")); defer { try? FileManager.default.removeItem(at: home.url) }
        let file = Journal(JournalHead(.vm, viy: "0", vm: "v"), home: home), j = RunnerJournal(file), redactor = Redactor()
        redactor.add(Secret("hunter-22"), account: "mail", field: "password")
        let r = asks("vm.exec", ["shell": .string("login hunter-22"), "person": .bool(true)])
        j.add(r, params: redactor.clean(r.params), client: "app-1", since: Date(), result: .object(["output": .string(String(repeating: "y", count: 900))]))
        j.person("control.taken"); j.end(nil)
        let text = try String(contentsOf: try #require(home.journals().first).url, encoding: .utf8), all = try home.journals()[0].entries()
        #expect(!text.contains("hunter-22") && text.contains("‹mail.password›"))
        #expect(all.map(\.client) == ["person", "person", "viy"] && all.map(\.action) == ["vm.exec", "control.taken", "end"])
        #expect(all[0].params?["person"] == nil && (all[0].result?["output"]?.string?.count ?? 0) < 600)
    }
}
