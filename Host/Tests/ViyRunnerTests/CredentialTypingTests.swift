import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

private let safari = AppInfo(pid: 5, name: "Safari", bundleID: "com.apple.Safari")
private let terminal = AppInfo(pid: 6, name: "Terminal", bundleID: "com.apple.Terminal")
private let lock = AppInfo(pid: 7, name: "loginwindow", bundleID: "com.apple.loginwindow")
private func field(_ role: String, editable: Bool = true, secure: Bool = false) -> FocusInfo.Field { .init(role: role, name: "F", editable: editable, secure: secure) }

@Suite struct FieldPolicyTests {
    private func code(_ f: FocusInfo, _ name: String, allow: Bool = false, ref: Bool = false) -> ViyError.Code? {
        do { try FieldPolicy.check(f, field: name, allowVisible: allow, ref: ref); return nil } catch { return (error as? ViyError)?.code }
    }
    private func ax(_ app: AppInfo?, _ field: FocusInfo.Field?, owner: AppInfo? = nil, onRef: Bool? = nil) -> FocusInfo {
        FocusInfo(accessibility: true, app: app, secureOwner: owner, field: field, token: "t", onRef: onRef)
    }
    private func plain(_ app: AppInfo?, owner: AppInfo? = nil, login: Bool = false) -> FocusInfo { FocusInfo(accessibility: false, loginScreen: login, app: app, secureOwner: owner, token: "t") }

    @Test(arguments: ["password", "pin", "anything"]) func secretsWithAccessibility(_ name: String) {
        let secure = field("TextField", secure: true)
        #expect(code(ax(safari, secure, owner: safari), name) == nil)
        #expect(code(ax(safari, secure), name) == .notSecureField)
        #expect(code(ax(safari, field("TextField"), owner: safari), name) == .notSecureField)
        #expect(code(ax(safari, field("TextField")), name) == .notSecureField)
        #expect(code(ax(safari, nil, owner: safari), name) == .notSecureField)
        // Terminal with "Secure Keyboard Entry" in the background proves nothing about Safari.
        #expect(code(ax(safari, field("TextField"), owner: terminal), name) == .notSecureField)
        // The lock screen, whatever it says about its field.
        #expect(code(ax(lock, nil, owner: lock), name) == nil)
        #expect(code(ax(lock, field("Window", editable: false), owner: lock), name) == nil)
        #expect(code(ax(lock, field("TextField"), owner: lock), name) == .notSecureField)
        #expect(code(ax(terminal, field("TextArea", editable: false)), name, allow: true) == nil)
    }

    @Test func secretsWithoutAccessibility() {
        #expect(code(plain(safari, owner: safari), "password") == nil)
        #expect(code(plain(safari), "password") == .notSecureField)
        #expect(code(plain(safari, owner: terminal), "password") == .notSecureField)
        #expect(code(plain(lock, owner: lock), "password") == nil)
        #expect(code(plain(lock, owner: lock, login: true), "password") == nil)
        #expect(code(plain(nil, login: true), "password") == .notSecureField)
        #expect(code(plain(terminal), "password", allow: true) == nil)
    }

    @Test(arguments: ["login", "email", "totp"]) func visibleFields(_ name: String) {
        #expect(code(ax(safari, field("TextField")), name) == nil)
        #expect(code(ax(safari, field("TextField", secure: true), owner: safari), name) == nil)
        #expect(code(ax(safari, field("Button", editable: false)), name) == .noEditableField)
        #expect(code(ax(safari, nil), name) == .noEditableField)
        #expect(code(ax(lock, nil, owner: lock), name) == nil)
        #expect(code(plain(safari), name) == nil)
    }

    @Test func aNamedElementHasToHaveTheFocus() {
        for onRef in [nil, false] as [Bool?] { #expect(code(ax(safari, field("TextField"), onRef: onRef), "login", ref: true) == .noEditableField) }
        #expect(code(ax(safari, field("TextField"), onRef: true), "login", ref: true) == nil)
    }
}

@Suite struct FieldCheckTests {
    /// Tools that are only silent now, as during a start, must not make typing blind.
    @Test func onlyAVMThatNeverHadGuestToolsCantBeChecked() {
        var had = VMMeta(); had.toolsVersion = "0.1.0"
        var root = VMMeta(); root.toolsCan = ["exec"]
        for meta in [had, root] { #expect(FieldCheck(wanted: true, connected: false, meta: meta) == .on) }
        #expect(FieldCheck(wanted: true, connected: true, meta: VMMeta()) == .on && FieldCheck(wanted: false, connected: true, meta: had) == .off)
        for wanted in [true, false] { #expect(FieldCheck(wanted: wanted, connected: false, meta: VMMeta()) == .impossible) }
    }

    @Test func secretsNeedThePermissionOfTheAccount() throws {
        func code(_ c: FieldCheck, _ field: String, _ allowed: Bool) -> ViyError.Code? {
            do { try c.allow(.init(account: "a", field: field, submit: false), Credential(allowUnchecked: allowed)); return nil } catch { return (error as? ViyError)?.code }
        }
        #expect(code(.impossible, "password", false) == .notSecureField && code(.impossible, "pin", false) == .notSecureField)
        #expect(code(.impossible, "password", true) == nil && code(.on, "password", false) == nil && code(.off, "password", false) == nil)
        for f in ["login", "email", "totp"] { #expect(code(.impossible, f, false) == nil) }
    }
}

@Suite @MainActor struct CredentialTyperTests {
    /// Remembers the keys and moves the focus after so many questions.
    @MainActor final class Desk {
        var asked = 0, moveAfter = Int.max, secureAfter = 0, fails = false
        var steps: [InputStep] = []
        var info = FocusInfo(accessibility: true, app: safari, secureOwner: safari, field: field("TextField", secure: true), token: "a")
        func focus(_ ref: String?) throws -> FocusInfo {
            asked += 1
            var i = info; i.onRef = ref.map { _ in true }
            if asked <= secureAfter { i.secureInput = false; i.secureOwner = nil; i.token = "early" }
            if asked > moveAfter { if fails { throw ViyError(.timeout, "x") }; i.token = "b" }
            return i
        }
        /// Keys pressed, without modifiers.
        var codes: [UInt16] { steps.compactMap { if case .key(let c, true, _) = $0 { c } else { nil } } }
        func type(_ text: String, submit: Bool = false, field: String = "password", allow: Bool = false) async throws -> TypeCredentialResult {
            var typer = CredentialTyper(focus: { try self.focus($0) }, press: { self.steps += $0 })
            typer.patience = secureAfter == .max ? .milliseconds(200) : .seconds(30); typer.loginPause = .milliseconds(200)
            return try await typer.type(Secret(text), .init(account: "acc", field: field, submit: submit), allowVisible: allow)
        }
    }

    @Test func replacesTheOldTextAndSubmits() async throws {
        let d = Desk(), r = try await d.type("aB", submit: true)
        #expect(r == .init(outcome: .typed, app: "Safari", name: "F", secure: true, submitted: true))
        #expect(d.codes == [0, 0, 11, 36])
        // Every modifier is let go.
        #expect(d.steps.last { if case .modifier = $0 { true } else { false } } == .modifier(code: 56, flags: 0))
    }

    /// Question 1 is the first look, 2 comes before Cmd+A, then one before each key and before Return.
    @Test(arguments: [false, true]) func aMovedFocusStopsAtEveryPosition(_ silent: Bool) async throws {
        for n in 1...6 {
            let d = Desk(); d.moveAfter = n; d.fails = silent
            let r = try await d.type("abcd", submit: true)
            if n < 6 { #expect(r.outcome == .interrupted && !r.submitted && d.codes.count == n - 1, "\(n)") }
            // All of it was typed, only Return would go elsewhere.
            else { #expect(r.outcome == .typed && !r.submitted && d.codes.count == 5) }
        }
    }

    @Test(arguments: ["κωδικός", "a\tb", "a\nb", "aé"]) func whatTheKeyboardLacksIsNotStarted(_ text: String) async {
        let d = Desk()
        do { _ = try await d.type(text); Issue.record("typed") } catch {
            let e = error as? ViyError
            #expect(e?.code == .unmappedCharacter && d.asked == 0 && d.steps.isEmpty)
            #expect(!"\(e!)".contains("κ") && !"\(e!)".contains("é"))
        }
    }

    @Test func aWrongFieldGetsNothing() async {
        let d = Desk(); d.info.field = field("TextField"); d.info.secureInput = false
        do { _ = try await d.type("abc"); Issue.record("typed") } catch { #expect((error as? ViyError)?.code == .notSecureField) }
        #expect(d.steps.isEmpty)
    }

    @Test func secureInputMayComeAMomentLater() async throws {
        let d = Desk(); d.secureAfter = 4
        #expect(try await d.type("ab").outcome == .typed && d.codes == [0, 0, 11])
        let never = Desk(); never.secureAfter = .max
        do { _ = try await never.type("ab"); Issue.record("typed") } catch { #expect((error as? ViyError)?.code == .notSecureField) }
        #expect(never.steps.isEmpty)
    }

    @Test func theLoginScreenGetsAMomentAndIsAskedAgain() async throws {
        let d = Desk(); d.info = FocusInfo(accessibility: false, loginScreen: true, app: lock, secureOwner: lock, token: "a")
        let began = ContinuousClock.now
        #expect(try await d.type("ab", submit: true).submitted)
        #expect(.now - began >= .milliseconds(200) && d.asked == 6 && d.codes == [0, 0, 11, 36])
    }

    @Test func withoutACheckNobodyIsAskedForTheFocus() async throws {
        let d = Desk(), typer = CredentialTyper(focus: { try d.focus($0) }, press: { d.steps += $0 })
        let r = try await typer.typeUnchecked(Secret("aB"), .init(account: "acc", field: "password", submit: true))
        #expect(r == .init(outcome: .typed, secure: false, submitted: true, checked: false))
        #expect(d.asked == 0 && d.codes == [0, 0, 11, 36])
        await #expect(throws: ViyError.self) { try await typer.typeUnchecked(Secret("aé"), .init(account: "acc", field: "password", submit: false)) }
        #expect(d.codes.count == 4)
    }

    @Test func aTerminalIsNotSelected() async throws {
        let d = Desk(); d.info = FocusInfo(accessibility: true, app: terminal, field: field("TextArea", editable: false), token: "a")
        _ = try await d.type("ab", allow: true)
        #expect(d.codes == [0, 11])
    }
}

@Suite @MainActor struct RedactorTests {
    @Test func anElementIsCleaned() {
        let r = Redactor(); var e = ElementInfo(ref: "e-1", depth: 0, role: "TextField", name: "of ann@example.com", value: .string("ann@example.com"))
        #expect(r.clean(e) == e)
        r.add(Secret("ann@example.com"), account: "mail", field: "email"); r.add(Secret("482915"), account: "mail", field: "totp")
        #expect(r.clean(e).value == .string("‹mail.email›") && r.clean(e).name == "of ‹mail.email›" && r.clean(e).ref == "e-1")
        e.value = .int(482_915)
        #expect(r.clean(e).value == .string("‹mail.totp›"))
    }

    @Test func valuesDisappearFromEverythingClientsRead() {
        let r = Redactor()
        r.add(Secret("hunter22"), account: "one", field: "password"); r.add(Secret("me@x.org"), account: "one", field: "email")
        r.add(Secret("me@x.org.ua"), account: "two", field: "email"); r.add(Secret("471100"), account: "one", field: "pin")
        let dirty: JSONValue = .object(["elements": .array([.object(["name": .string("Hi me@x.org!"), "value": .int(471100), "role": .string("TextField")])]),
                                        "output": .string("a hunter22 b hunter22, me@x.org.ua"), "count": .int(471100)])
        #expect(r.clean(dirty) == .object(["elements": .array([.object(["name": .string("Hi ‹one.email›!"), "value": .string("‹one.pin›"), "role": .string("TextField")])]),
                                           "output": .string("a ‹one.password› b ‹one.password›, ‹two.email›"), "count": .int(471100)]))
        let e = r.clean(ViyError(.actionUnsupported, "TextField \"me@x.org\" no", hint: "hunter22")) as? ViyError
        #expect(e?.message == "TextField \"‹one.email›\" no" && e?.hint == "‹one.password›" && e?.code == .actionUnsupported)
    }

    /// A command prints a lot, and only the end of it is told. What is left of a value there is still most of it.
    @Test func aValueThatWasCutIsCleanedToo() {
        let r = Redactor(); r.add(Secret("correcthorse"), account: "a", field: "password")
        func out(_ s: String, _ truncated: Bool) -> String? { if case .object(let o) = r.clean(.object(["output": .string(s), "errors": .string(""), "truncated": .bool(truncated)])) { o["output"]?.string } else { nil } }
        #expect(out("recthorse\nand more", true) == "‹a.password›\nand more" && out("x correcth", true) == "x ‹a.password›")
        #expect(out("recthorse\nand more", false) == "recthorse\nand more" && out("se x", true) == "se x")
        #expect(r.clean(.object(["truncated": .array([.string("limit")]), "output": .string("recthorse")])) == .object(["truncated": .array([.string("limit")]), "output": .string("recthorse")]))
    }

    @Test func shortValuesTheUsersNameAndOurOwnWordsStay() {
        let r = Redactor()
        r.add(Secret("abc"), account: "a", field: "password"); r.add(Secret("admin"), account: "macos", field: "login"); r.add(Secret("window.opened"), account: "a", field: "password")
        let v: JSONValue = .object(["type": .string("window.opened"), "output": .string("/Users/admin/abc")])
        #expect(r.clean(v) == v)
        r.add(Secret("secretpw"), account: "macos", field: "password")
        #expect(r.clean("x secretpw") == "x ‹macos.password›")
    }
}
