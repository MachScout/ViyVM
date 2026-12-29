import Foundation
import Testing
@testable import ViyImageBuilder
import ViyCore
import ViyProtocol

private let account = GuestAccount(user: "ann", password: Secret("q7"), fullName: "Ann Example")

/// A machine that shows the same words all the time, or those that `now` gives, and remembers what was typed.
private final class FakeGuest: GuestDriver {
    var now: (FakeGuest) -> [String] = { _ in [] }, typed: [InputAction] = [], lines: [String] = [], failsAt: Int?
    init() { super.init(home: Home(url: FileManager.default.temporaryDirectory.appending(path: "viy-none")), name: "v") }
    override func log(_ text: String) { lines.append(text) }
    override func keepPicture() -> String { "/picture.png" }
    override func perform(_ actions: [InputAction]) throws {
        typed += actions
        if typed.contains(where: { if case .secret = $0 { true } else { false } }), failsAt != nil { throw failed("the VM is gone, it showed q7") }
    }
    override func texts() throws -> [RecognizedText] {
        now(self).enumerated().map { RecognizedText(text: $1, frame: Rect(x: $1 == "OK" ? 820 : 60, y: $1 == "Finder" ? 5 : 100 + Double($0) * 20, width: 60, height: 14)) }
    }
    override func texts(in region: Rect?, drawnOut: Bool = false) throws -> [RecognizedText] { try texts() }
    override func exec(_ command: String...) throws -> Ran { try JSONDecoder().decode(Ran.self, from: Data(#"{"status": 0, "output": "", "errors": "", "timedOut": false}"#.utf8)) }
    override func status() throws -> VMStatus {
        var s = VMStatus(name: "v", state: .guestReady, display: Rect(x: 0, y: 0, width: 1280, height: 800), screenSource: nil)
        s.windows = [WindowInfo(id: "w1", app: AppInfo(pid: 1, name: "System Settings", bundleID: "com.apple.systempreferences"), frame: Rect(x: 200, y: 50, width: 700, height: 600), layer: 0)]
        return s
    }
    var secrets: Int { typed.count { if case .secret = $0 { true } else { false } } }
    /// What the journal of the runner keeps of all that, and what was sent.
    func journal() throws -> (kept: String, sent: String) {
        let p = try JSONValue(encoding: ["actions": typed]), e = JSONEncoder(); e.outputFormatting = .withoutEscapingSlashes
        return (String(decoding: try e.encode(InputAction.told(p)), as: UTF8.self), String(decoding: try e.encode(p), as: UTF8.self))
    }
}

/// ViyVM types the password of a VM's user itself while it sets the VM up. `q7` is a short one: no rule about its length may be needed.
@Suite struct SecretTests {
    enum Way: String, CaseIterable { case sudo, stopAsking, logIn, accessibility, accessibility27 }
    private func go(_ way: Way, _ g: FakeGuest) throws {
        switch way {
        case .sudo: g.now = { _ in ["Password:", "DONE"] }; try g.sudo("true", account, done: "DONE", 1)
        case .stopAsking: g.now = { _ in ["Password:", "Enter password for ann:", "LOGIN42", "LOCK42"] }; try g.stopAsking(account)
        case .logIn: g.now = { $0.secrets == 0 ? ["Ann Example", "Enter Password", "Restart", "Shut Down"] : ["Finder"] }; #expect(try g.logIn(account))
        case .accessibility: g.now = { _ in ["Open System Settings", "Allow the applications below to control your computer.", "ViyGuestTools", "Modify Settings", "Password"] }; try g.turnOnAccessibility(account)
        case .accessibility27:
            g.now = { g in
                let ok = g.typed.count { if case .click(let x, _, _, _, _) = $0 { x > 840 } else { false } }
                return ["Apps that override system and app protections will appear here", "Recently Requested", "ViyGuestTools", "Override System Protections", "Please review what this app will be able to do", "Allow System Override", "Modify Settings", "Password"] + (ok < 5 ? ["OK"] : [])
            }
            try g.overrideProtections(account)
        }
    }

    @Test(arguments: Way.allCases) func theJournalHasNoPassword(_ way: Way) throws {
        let g = FakeGuest(); try go(way, g)
        let j = try g.journal()
        #expect(g.secrets > 0 && j.sent.contains("q7") && !j.kept.contains("q7") && j.kept.contains("‹macos.password›") && !j.kept.contains("ann\""), "\(j.kept)")
        #expect(!g.lines.joined().contains("q7"))
    }

    @Test(arguments: [Way.sudo, .stopAsking, .logIn, .accessibility]) func norHasAFailureInTheMiddle(_ way: Way) throws {
        let g = FakeGuest(); g.failsAt = 1; g.account = account
        do { try go(way, g); Issue.record("did not fail") } catch { #expect(!"\(error)".contains("q7") && "\(error)".contains("‹password›"), "\(error)") }
        #expect(try !g.journal().kept.contains("q7"))
    }

    @Test func theFirstStartTellsNoPartOfTheAccount() throws {
        final class Screen: RecipeScreen {
            let g = FakeGuest(), size = (width: 1280.0, height: 800.0)
            func texts() -> [RecognizedText] { [RecognizedText(text: g.typed.isEmpty ? "Create a user" : "Finder", frame: Rect(x: 60, y: 5, width: 60, height: 14))] }
            func perform(_ a: [InputAction]) throws { try g.perform(a) }
            func checkbox(leftOf text: RecognizedText) -> (on: Bool, x: Double, y: Double)? { nil }
            func keepPicture() -> String { "" }
        }
        let s = Screen(), recipe = try Recipe(json: Data(#"{"screens": [{"name": "user", "see": ["Create a user"], "do": [{"account": "fullName"}, {"account": "user"}, {"account": "password"}]}]}"#.utf8))
        try RecipeRunner(recipe: recipe, account: account).run(on: s) { $0.contains { $0.text == "Finder" } }
        let j = try s.g.journal()
        for v in ["q7", "Ann Example", "\"ann\""] { #expect(j.sent.contains(v) && !j.kept.contains(v)) }
    }

    @Test func whatAScreenSaysIsToldWithoutTheAccount() throws {
        #expect(account.hidden(in: "Enter password for ann: q7 | Ann Example | /Users/ann/x | ann-mac | Joann") == "Enter password for ‹user›: ‹password› | ‹fullName› | /Users/ann/x | ann-mac | Joann")
        #expect(GuestAccount(user: "ann", password: Secret(""), fullName: "").hidden(in: "a b") == "a b")
        // The names that ViyVM gives are none of a person.
        #expect(GuestAccount.made().hidden(in: "ViyVM guest tools installed; viy list") == "ViyVM guest tools installed; viy list")
        let g = FakeGuest(); g.account = account; g.now = { _ in ["Ann Example", "Enter Password"] }
        #expect { try g.wait("the desktop", 0.1) { _ in nil as Bool? } } throws: { "\($0)".contains("‹fullName›") && !"\($0)".contains("Ann Example") }
    }

    @Test func anAnswerThatDoesNotComeIsUnknown() throws {
        let g = FakeGuest(); var n = 0
        #expect(try g.answer(within: 0.1) { nil as Bool? } == nil)
        #expect(try g.answer(within: 5) { () -> Bool? in n += 1; return n > 2 ? true : nil } == true)
    }
}
