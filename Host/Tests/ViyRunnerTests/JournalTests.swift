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

    @Test func argumentsOfABuildAreNotWritten() throws {
        let home = Home(url: FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString)")); defer { try? FileManager.default.removeItem(at: home.url) }
        let j = RunnerJournal(Journal(JournalHead(.vm, viy: "0", vm: "v"), home: home))
        let r = ExecRequest(command: ["/usr/bin/env", "TOKEN=hunter-22", "/bin/sh", "-c", "exec", "/x/My", "hunter-23"], background: true, secret: true), q = Request(id: 1, method: r.method, params: try JSONValue(encoding: r))
        j.add(q, params: q.params, client: "mcp-1", since: Date(), result: try JSONValue(encoding: CommandState(id: "c1-k7mq", running: true, seconds: 0))); j.end(nil)
        let text = try String(contentsOf: try #require(home.journals().first).url, encoding: .utf8), all = try home.journals()[0].entries()
        #expect(!text.contains("hunter") && all[0].words == "run TOKEN=… /x/My …")
        // A test that is made from it says that something is missing.
        #expect(TestMaker.client(in: all) == "mcp-1")
    }

    /// Also a short one, which nobody could look for in a text; and when the request can't be read.
    @Test func whatIsTypedAsASecretIsNotWritten() throws {
        let home = Home(url: FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString)")); defer { try? FileManager.default.removeItem(at: home.url) }
        let j = RunnerJournal(Journal(JournalHead(.vm, viy: "0", vm: "v"), home: home)), redactor = Redactor()
        let good = asks("vm.input", ["actions": try JSONValue(encoding: [InputAction.key("cmd+a"), .secret("q7", field: "password"), .type("hello")])])
        let bad = asks("vm.input", ["actions": .array([.object(["action": .string("typ"), "text": .string("q7"), "secret": .bool(true)])])])
        for r in [good, bad] { j.add(r, params: redactor.clean(r.params), client: "driver", since: Date(), error: ViyError(.vmFailed, "gone")) }
        j.end(nil)
        let f = try #require(home.journals().first), text = try String(contentsOf: f.url, encoding: .utf8)
        #expect(!text.contains("q7") && text.contains("hello"))
        #expect(try f.entries()[0].words == "key cmd+a; type the password; type \"hello\"")
        #expect(!Question.details("vm.input", InputAction.told(good.params)).contains("q7"))
    }

    @Test func aPasswordIsKnownBeforeItIsTyped() throws {
        let r = Redactor(), plan = InputPlan(width: 100, height: 100, naturalScrolling: true)
        r.learn([.secret("hunter-22", field: "password"), .secret("ann-lee", field: "user"), .type("other-text")])
        #expect(r.clean("hunter-22 ann-lee other-text") == "‹macos.password› ann-lee other-text")
        #expect(try plan.steps([.secret("aB", field: "password")]) == plan.steps([.type("aB")]))
        #expect { _ = try plan.steps([.secret("aé", field: "password")]) } throws: { !"\($0)".contains("é") && ($0 as? ViyError)?.code == .unmappedCharacter }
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
