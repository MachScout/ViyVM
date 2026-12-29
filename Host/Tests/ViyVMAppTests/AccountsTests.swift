import AppKit
import Synchronization
import Testing
import ViyCore
import ViyProtocol
@testable import ViyVMApp

/// Does what `viy credentials …` does, on accounts in memory.
final class FakeViy: Sendable {
    let store = InMemoryCredentialStore(["onedrive": Credential(fields: ["login": Secret("me@example.com"), "password": Secret("hunter2"), "totp": Secret("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")]),
                                         "macos:ventura-13.6": Credential(fields: ["login": Secret("viy"), "password": Secret("hunter2")]), "github": Credential(fields: ["password": Secret("x")])])
    let asked = Mutex(0), agrees = Mutex(true), calls = Mutex<[[String]]>([])

    func run(_ a: [String], _ input: Data?) throws -> Data {
        calls.withLock { $0.append(a) }
        switch a[1] {
        case "list": return try JSONEncoder().encode(store.list())
        case "show":
            asked.withLock { $0 += 1 }
            guard agrees.withLock({ $0 }) else { throw ViyError(.userRefused, "no") }
            return try JSONEncoder().encode(ShownCredential(try store.find(a[2]), account: a[2]))
        case "edit": return try JSONEncoder().encode(CredentialEdit(json: input ?? Data()).apply(to: store, a[2]))
        case "remove": try store.remove(a[2]); return Data()
        default: throw ViyError(.badRequest, "?")
        }
    }
}

extension Accounts {
    static func sample(_ viy: FakeViy = FakeViy(), patience: Double = 60, board: NSPasteboard = NSPasteboard(name: .init("viy-tests"))) -> Accounts {
        Accounts(viy.store.list(), patience: patience, board: board) { try viy.run($0, $1) }
    }
}

@Suite @MainActor struct AccountsTests {
    @Test func aValueIsSeenOnlyAfterAYesAndNotForLong() async throws {
        let viy = FakeViy(), a = Accounts.sample(viy)
        await a.refresh()
        #expect(a.others.map(\.account) == ["github", "onedrive"] && a.machines.map(\.account) == ["macos:ventura-13.6"])
        viy.agrees.withLock { $0 = false }
        await a.show("password", of: "onedrive")
        #expect(a.value("password", of: "onedrive") == nil && a.problem == nil, "a no is not a problem")
        viy.agrees.withLock { $0 = true }
        await a.show("password", of: "onedrive")
        #expect(a.value("password", of: "onedrive") == "hunter2" && a.value("login", of: "onedrive") == nil && a.value("password", of: "github") == nil)
        await a.show("totp", of: "onedrive")
        #expect(a.value("totp", of: "onedrive")?.count == 6 && viy.asked.withLock { $0 } == 2, "one question for the whole account")
        a.forget()
        #expect(a.value("password", of: "onedrive") == nil && a.shown == nil && a.open.isEmpty)
        let short = Accounts.sample(viy, patience: 0.3)
        await short.show("password", of: "onedrive")
        #expect(await soon { short.shown == nil } && short.value("password", of: "onedrive") == nil)
    }

    /// The main thread may be busy with other tests for a while.
    private func soon(_ now: () -> Bool) async -> Bool {
        for _ in 0..<600 { if now() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
        return now()
    }

    @Test func theClipboardIsClearedUnlessItHoldsSomethingElse() async throws {
        let board = NSPasteboard(name: .init("viy-tests-copy")), a = Accounts.sample(patience: 0.8, board: board); defer { board.releaseGlobally() }
        await a.copy("password", of: "onedrive")
        #expect(board.string(forType: .string) == "hunter2" && board.types?.contains(Accounts.concealed) == true && a.value("password", of: "onedrive") == nil, "copying shows nothing")
        a.forget()
        #expect(await soon { board.string(forType: .string) == nil })
        await a.copy("password", of: "onedrive")
        board.clearContents(); board.setString("mine", forType: .string)
        try await Task.sleep(for: .seconds(1.2))
        #expect(board.string(forType: .string) == "mine")
    }

    @Test func onlyWhatThePersonHasReadIsForced() async throws {
        let viy = FakeViy(); var used = CredentialSummary(account: "github", fields: ["password"]); used.usedBy = ["VM a"]
        let a = Accounts([used, CredentialSummary(account: "onedrive", fields: ["password"])]) { try viy.run($0, $1) }
        await a.remove("onedrive")
        #expect(viy.calls.withLock { $0.first } == ["credentials", "remove", "onedrive"], "viy looks itself who uses it")
        let b = Accounts([used]) { try viy.run($0, $1) }; await b.remove("github")
        #expect(viy.calls.withLock { $0 }.contains(["credentials", "remove", "github", "--force"]))
    }

    @Test func draftsBecomeChanges() async throws {
        let viy = FakeViy(), a = Accounts.sample(viy); await a.refresh()
        var d = AccountDraft(a.list.first { $0.account == "onedrive" })
        #expect(!d.changed && d.edit == CredentialEdit() && d.fields.map(\.name) == ["login", "password", "totp"])
        d.fields[1].text = "new-one"; d.fields.removeAll { $0.name == "totp" }; d.name = "work"; d.allowVisible = true; d.allowUnchecked = true
        d.sites = "login.example.com, *.example.org"; d.apps = "com.apple.Safari"; d.visibleFields = "code pin"; d.confirm = true
        #expect(d.problem(taken: ["github", "onedrive"]) == nil && d.problem(taken: ["work"]) != nil)
        var wanted = Credential(fields: ["login": Secret("me@example.com"), "password": Secret("new-one")], allowVisible: true, allowUnchecked: true)
        wanted.visibleFields = ["code", "pin"]; wanted.confirm = true; wanted.binding = try AccountBinding(apps: ["com.apple.Safari"], sites: ["https://*.example.org", "login.example.com"])
        let now = try #require(await a.save("onedrive", d.edit))
        #expect(now.account == "work" && viy.store.read("work") == wanted && viy.store.read("onedrive") == nil)
        #expect(!viy.calls.withLock { $0 }.joined().contains { $0.contains("new-one") }, "values are never arguments")

        var again = AccountDraft(now); #expect(!again.changed && again.sites == "https://*.example.org, https://login.example.com" && again.confirm)
        again.sites = "ftp://a.example"; #expect(again.problem(taken: [])?.isEmpty == false)
        again.sites = ""; again.apps = "Safari"; #expect(again.problem(taken: [])?.isEmpty == false)
        again.apps = ""; #expect(again.problem(taken: []) == nil && again.edit.apps == [] && again.edit.sites == [] && again.edit.visibleFields == nil)

        var n = AccountDraft(nil); #expect(!n.changed && n.problem(taken: []) == "")
        n.name = "github"; n.fields[1].text = "x"; #expect(n.problem(taken: ["github"])?.isEmpty == false && n.edit.new)
        #expect(await a.save("github", n.edit) == nil && a.problem != nil && viy.store.read("github")?.fields["password"] == Secret("x"), "a new account replaces none")
        n.fields.append(.init(name: "totp", old: false, text: "bad!")); #expect(n.problem(taken: [])?.isEmpty == false)
    }
}
