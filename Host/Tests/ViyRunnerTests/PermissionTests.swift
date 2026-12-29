import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

/// A Mac with a System Settings that is made up after what 13.6, 14.6.1, 15.6.1, 26.6.2 and 27.3.1 showed: which sheets come, and where the password is asked for.
@MainActor private final class MadeUpMac: PermissionDesk, WaitSource {
    enum Pane { case privacy, disk, accessibility, security, extensions, network, filters }
    enum Extension { case absent, waiting, on, off
        var words: String { switch self { case .absent: ""; case .waiting: "activated waiting for user"; case .on: "activated enabled"; case .off: "activated disabled" } }
    }
    let os: Int
    var password = true, rightPassword = true
    /// Nil: not in the list.
    var disk: Bool?, control: Bool?, ext = Extension.absent, filter: Bool?, build = "cdhash H\"1\"", asksForFilter = false, note = false, lateNote = false, background = true, inFront = false, busy = 0, menu = false, twins = "[]", resets = true, keeps = false
    /// Text of a window of SecurityAgent that belongs to somebody else; a second row with the same name; another application in front that does not give way.
    var foreign: String?, foreignName: String?, row: String?, double = false, stubborn = false, otherFilter = false, foreignPressed = false, files: [String] = [], covered = false, allowsLost = 0, called = "Probe", silence = 0.0, silent = ContinuousClock.now, sent: [InputAction] = []
    /// What macOS gives; the switch alone is not enough.
    private(set) var givenTo: String?
    private(set) var typed = 0, didReset = false
    private var pane: Pane?, sheets: [(texts: [String], buttons: [(String, () -> Void)])] = [], asks: (() -> Void)?, panel = false, field: String?, chosen = false, notes: [String: String] = [:]
    private var acts: [String: () -> Void] = [:], refs = 0

    init(_ os: Int) { self.os = os }
    var source: any WaitSource { self }
    var works: Bool { disk == true && givenTo == build }

    // MARK: The programs

    func run(_ c: [String]) async throws -> ExecResult {
        func ok(_ s: String = "", _ status: Int32 = 0) -> ExecResult { ExecResult(status: status, output: s, errors: "") }
        switch URL(filePath: c[0]).lastPathComponent {
        case "osascript" where c.last == "com.example.Probe.ext": return ok(#"{"name":"Probe.app","path":"/Applications/Probe.app","inside":["com.example.Probe.ext.systemextension"],"isExtension":true}"#)
        case "osascript": return ok(c.last == "com.example.Probe" ? #"{"name":"\#(called).app","path":"/Applications/\#(called).app","inside":["com.example.Probe.ext.systemextension"],"isExtension":false,"twins":\#(twins)}"# : "\n")
        case "codesign": return ExecResult(status: 0, output: "", errors: "Executable=x\ndesignated => \(build)\n")
        case "defaults":
            if c[1] == "write" { notes[c[3]] = c[5]; return ok() }
            return notes[c[3]].map { ok($0 + "\n") } ?? ok("", 1)
        case "tccutil":
            guard resets else { return ok("", 70) }
            didReset = true; if keeps { return ok() }; if c[2] == "Accessibility" { control = nil } else { disk = nil }; givenTo = nil; return ok()
        case "pkill": pane = nil; sheets = []; panel = false; field = nil; if os == 13 { asks = nil }; return ok()
        case "open" where c[1] == "-b": inFront = pane != nil && !stubborn && (files.isEmpty || covered); return ok()
        case "open":
            // The application that asks lies over System Settings.
            inFront = false
            let l = c[1]
            pane = l.contains("ExtensionsPreferences") ? .extensions : l.contains("Network-Settings") ? .network : l.hasSuffix("Security") ? .security : l.hasSuffix("Accessibility") ? .accessibility : os == 27 ? .privacy : .disk
            return ok()
        case "systemextensionsctl":
            return ok(ext == .absent ? "0 extension(s)\n" : "1 extension(s)\n--- com.apple.system_extension.endpoint_security (Go to 'x')\nenabled\tactive\tteamID\tbundleID (version)\tname\t[state]\n\(ext == .on ? "*" : "")\t*\tT1\tcom.example.Probe.ext (1.0/1)\tProbeExt\t[\(ext.words)]\n")
        case "plutil": return filter.map { ok(archive($0)) } ?? ok("", 1)
        default: return ok()
        }
    }
    private func archive(_ on: Bool) -> String {
        func to(_ n: Int) -> String { "<dict><key>CF$UID</key><integer>\(n)</integer></dict>" }
        return """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>$objects</key><array><string>$null</string>
        <dict><key>ContentFilter</key>\(to(2))<key>Application</key>\(to(4))</dict>
        <dict><key>Enabled</key><\(on)/><key>Provider</key>\(to(3))</dict>
        <dict><key>DataProviderBundleIdentifier</key>\(to(5))</dict>
        <string>com.example.Probe</string><string>com.example.Probe.ext</string></array></dict></plist>
        """
    }

    // MARK: The screen

    private func e(_ depth: Int, _ role: String, _ name: String? = nil, id: String? = nil, value: JSONValue? = nil, states: [String] = [], press: Bool = true, _ act: (() -> Void)? = nil) -> ElementInfo {
        refs += 1
        let ref = "e-\(refs)"
        acts[ref] = act
        return ElementInfo(ref: ref, depth: depth, role: role, name: name, identifier: id, value: value, states: states, actions: act != nil && press ? ["press"] : [], frame: Rect(x: 0, y: 0, width: 9, height: 9))
    }
    private func text(_ depth: Int, _ s: String) -> ElementInfo { e(depth, "StaticText", value: .string(s)) }

    private func toggleDisk() {
        guard disk == false else { return ask { self.disk = false; self.givenTo = nil } }
        let give = { self.ask { self.disk = true; self.givenTo = self.build } }
        guard os == 27 else { return give() }
        sheets = [(["Probe wants more"], [("Allow Single Folders", {}), ("Bypass System Protections", { [unowned self] in sheets = [(["Probe will"], [("OK, read all", { [unowned self] in
            sheets = [(["Sure?"], [("Turn On Full Disk Access", { [unowned self] in sheets = []; give() }), ("Cancel", {})])] })])] })])]
    }
    private func ask(_ then: @escaping () -> Void) { asks = then }

    private var settings: [ElementInfo] {
        guard let pane else { return [] }
        var all = [e(0, "Window", "Settings", id: os == 27 ? "Main" : "main")]
        switch pane {
        case .privacy: all.append(e(1, "Button", "Full Disk Access", id: "Full Disk Access_Navigator_1") { self.pane = .disk })
        case .disk:
            if let disk { all += [text(1, row ?? called), e(1, "CheckBox", id: os == 13 ? nil : "\(row ?? called)_Toggle", value: .int(disk ? 1 : 0)) { self.toggleDisk() }] + (double ? [text(1, "Probe"), e(1, "CheckBox", id: os == 13 ? nil : "Probe_Toggle", value: .int(1)) { self.foreignPressed = true }] : []) }
            all.append(e(1, "Button", "Add") { self.ask { self.panel = true } })
        case .accessibility where os == 27:
            if control == true { all.append(e(1, "Button", "Details", id: "Probe_Details") { self.sheets = [(["Probe can"], [("Remove Access", { [unowned self] in sheets = []; ask { self.control = nil } })])] }) }
            all.append(e(1, "MenuButton", "Add") { self.ask { self.panel = true } })
        case .accessibility:
            if let control { all += [text(1, "Probe"), e(1, "CheckBox", id: os == 13 ? nil : "Probe_Toggle", value: .int(control ? 1 : 0)) { self.ask { self.control = !control } }] }
            all.append(e(1, "Button", "Add") { self.ask { self.panel = true } })
        case .security:
            if ext == .waiting { all += [text(1, "System software from application “Probe” was blocked from loading."), e(1, "Button", "Allow") { self.ask { self.allowsLost -= 1; if self.allowsLost < 0 { self.ext = .on } } }] }
            // Another application whose name begins the same.
            all = [all[0], text(1, "System software from application “Probe Helper” was blocked from loading."), e(1, "Button", "Allow") { self.foreignPressed = true }] + all.dropFirst()
        case .network:
            all.append(e(1, "Button", "Firewall, Inactive") {})
            if filter != nil { all.append(e(1, "Button", "Filters, Active") { self.pane = .filters }) }
        case .filters:
            all += [text(3, "com.example.Probe"), text(3, "Content Filter"), e(3, "PopUpButton", "Status", value: .string(filter == true ? "Enabled" : "Disabled")) { self.menu = true }]
            if menu { all += [true, false].map { on in e(4, "MenuItem", on ? "Enabled" : "Disabled") { self.menu = false; self.ask { self.filter = on } } } }
        case .extensions:
            // Behind the sheet are the login items, with the same name.
            all += [text(1, "ProbeExt"), e(1, "CheckBox", id: "background-switch-ProbeExt", value: .int(1)) { self.background = false }]
            if lateNote { lateNote = false; note = true }
            all += [e(1, "Sheet"), text(2, "Probe"), text(2, "ProbeExt"),
                    e(2, "CheckBox", value: .int(ext == .on ? 1 : 0), press: false) { self.ask { self.ext = self.ext == .on ? .off : .on } }, e(2, "Button", "Done") { self.pane = .privacy }]
        }
        if let s = sheets.last { all += [e(1, "Sheet")] + s.texts.map { text(2, $0) } + s.buttons.map { b in e(2, "Button", b.0, id: b.0 == "Remove Access" ? "AccessibilityDestinationsSheet_GlobalRow" : nil, b.1) } }
        if panel {
            all.append(e(1, "Sheet", id: "open-panel"))
            if let field { all += [e(2, "TextField", id: "PathTextField", value: .string(field)), e(3, "Row", states: ["selected"])] }
            all.append(e(2, "Button", "Open", id: "OKButton", states: chosen ? [] : ["disabled"]) { self.panel = false; if self.pane == .accessibility { self.control = true } else { self.disk = self.os == 27 ? false : true; if self.os != 27 { self.givenTo = self.build } } })
        }
        if asks != nil, !agentAsks { all += [e(1, "Sheet"), secret(2)] }
        return all
    }
    private func secret(_ d: Int) -> ElementInfo { e(d, "TextField", "Password", states: ["secure"]) }
    private var agentAsks: Bool { pane == .extensions || pane == .filters }

    private var agent: [ElementInfo] {
        var all: [ElementInfo] = []
        func window(_ name: String?, _ words: String, _ then: @escaping () -> Void) { all += [e(0, "Window")] + (name.map { [text(1, $0)] } ?? []) + [text(1, words), secret(1), e(1, "Button", "OK", then), e(1, "Button", "Cancel", then)] }
        if agentAsks, asks != nil { window(os == 13 ? (pane == .filters ? "VPN" : "System Extensions") : nil, pane == .filters ? "VPN is trying to modify your system settings." : "System Extensions is trying to modify a System Extension.") {} }
        if let foreign { window(foreignName, foreign) { self.foreignPressed = true } }
        return all
    }
    private var questions: [ElementInfo] {
        if let q = files.first { return [e(0, "Window"), text(1, q), e(1, "Button", "Help", press: false) {}, e(1, "Button", "Don’t Allow", press: false) { self.foreignPressed = true }, e(1, "Button", "OK", press: false) { self.files.removeFirst() }] }
        if otherFilter { return [e(0, "Window"), text(1, "“Probe Helper” Would Like to Filter Network Content"), e(1, "Button", "Allow") { self.foreignPressed = true }] }
        if note { return [e(0, "Window"), text(1, "“Probe” would like to use a new endpoint security extension"), e(1, "Button", "OK") { self.note = false }, e(1, "Button", "Open System Settings") {}] }
        if asksForFilter { return [e(0, "Window"), text(1, "“Probe” Would Like to Filter Network Content"), e(1, "Button", "Don’t Allow") {}, e(1, "Button", "Allow") { self.allowFilter() }] }
        return []
    }
    private func allowFilter() { asksForFilter = false; filter = true }

    func elements(_ r: ElementsRequest) async throws -> ElementList {
        // It gave no answer while SecurityAgent asked.
        if r.app == SettingsRun.settings, agentAsks, asks != nil { return ElementList(elements: [], truncated: ["no_answer"]) }
        if r.app == SettingsRun.settings, .now < silent { return ElementList(elements: [], truncated: ["no_answer"]) }
        return ElementList(elements: r.app == SettingsRun.settings ? settings : r.app == SettingsRun.agent ? agent : questions)
    }
    func status(brief: Bool) async -> VMStatus {
        var s = VMStatus(name: "vm", state: .guestReady, display: Rect(x: 0, y: 0, width: 100, height: 100), screenSource: nil)
        func window(_ id: String) -> WindowInfo { WindowInfo(id: "w1", app: AppInfo(pid: 1, name: id, bundleID: id), title: "", frame: s.display, layer: 0) }
        s.apps = pane == nil ? [] : [AppInfo(pid: 1, name: "System Settings", bundleID: SettingsRun.settings)]
        s.activeApp = inFront ? s.apps?.first : nil
        s.windows = (pane == nil ? [] : [window(SettingsRun.settings)]) + (agentAsks && asks != nil || foreign != nil ? [window(SettingsRun.agent)] : []) + (note || asksForFilter || otherFilter || !files.isEmpty ? [window(SettingsRun.notes)] : [])
        return s
    }
    func texts(in region: Rect?, enough: @escaping @Sendable ([RecognizedText]) -> Bool) async throws -> [RecognizedText] { [] }
    let events = EventLog(run: "r"), networkCursor: String? = nil
    func network(_ c: WaitCondition, since: String) throws -> WaitFound? { nil }
    func glance() async -> (cells: [UInt8], columns: Int)? { nil }

    // MARK: The person

    func act(_ r: ElementActionRequest) async throws {
        if r.action == .setValue { field = field.map { _ in r.value?.string ?? "" }; silent = .now + .seconds(silence); return }
        guard let a = acts[r.ref] else { throw ViyError(.staleRef, "gone") }
        // Busy: the first time it did it without an answer, the second time not at all.
        busy -= 1
        if busy == 0 { throw ViyError(.timeout, "no answer") }
        a()
        if busy == 1 { throw ViyError(.timeout, "no answer") }
    }
    func input(_ actions: [InputAction]) async throws {
        for a in actions {
            sent.append(a)
            if !files.isEmpty, !inFront, case .clickElement(let t, _, _, _, _) = a { if covered { throw ViyError(.windowNotFound, "another window covers it") }; acts[t.ref!]?(); continue }
            #expect(inFront, "keys or a click went to another application")
            switch a {
            case .clickElement(let t, _, _, _, _): acts[t.ref!]?()
            case .key("cmd+shift+g"): if panel { field = "" }
            case .key("return"): if field == "/Applications/\(called).app" { field = nil; chosen = true }
            case .type: Issue.record("text with keys of the US keyboard")
            default: break
            }
        }
    }
    func checkPassword() async throws { guard password else { throw ViyError(.credentialNotFound, "no password") } }
    func typePassword(_ ref: String) async throws -> TypeCredentialResult {
        typed += 1
        if rightPassword { let then = asks; asks = nil; then?() }
        return .init(outcome: .typed, secure: true, submitted: true)
    }

    func change(_ p: PermissionKind, revoke: Bool = false, app: String = "com.example.Probe") async throws -> PermissionResult {
        try await PermissionMethods.change(.init(permission: p, app: app, revoke: revoke ? true : nil), os: "\(os).3", self, pace: 0.02)
    }
}

@Suite @MainActor struct PermissionTests {
    private func error(_ body: () async throws -> Any) async -> ViyError? { do { _ = try await body(); return nil } catch { return error as? ViyError } }

    @Test(arguments: PermissionRequest.systems) func listsAreChangedBothWaysAndTwice(os: Int) async throws {
        for p in [PermissionKind.fullDiskAccess, .accessibility] {
            let mac = MadeUpMac(os)
            func now() -> Bool { p == .accessibility ? mac.control == true : mac.works }
            let first = try await mac.change(p)
            #expect(first.granted && first.changed && now() && first.name == "Probe" && first.steps.contains("password") && !mac.didReset)
            let again = try await mac.change(p)
            #expect(again.granted && !again.changed && again.steps.isEmpty)
            let back = try await mac.change(p, revoke: true)
            #expect(!back.granted && back.changed && !now())
            #expect(try await !mac.change(p, revoke: true).changed)
            #expect(try await mac.change(p).changed && now())
        }
    }

    /// Seen on 13.6: the question of a command that was ended keeps System Settings behind it.
    @Test func openQuestionsAboutFilesAreAllowed() async throws {
        let files = "“Probe” would like to access files in your Desktop folder.", data = "“Probe” would like to access data from other apps."
        let mac = MadeUpMac(13)
        mac.files = [files, data]
        let r = try await mac.change(.fullDiskAccess)
        #expect(r.granted && mac.works && mac.files.isEmpty && !mac.foreignPressed && r.steps.prefix(2) == ["OK of the question about files", "OK of the question about files"])
        // On 14.6.1 another question lay over it, and System Settings came to the front all the same.
        let behind = MadeUpMac(14)
        behind.files = [files]; behind.covered = true
        #expect(try await behind.change(.fullDiskAccess).granted && behind.files == [files])
        // What the permission does not cover, and what is asked for somebody else, is left alone.
        for (p, revoke, q) in [(PermissionKind.fullDiskAccess, false, "“Probe” wants access to control “System Events”."), (.fullDiskAccess, false, "“Probe Helper” would like to access files in your Desktop folder."), (.accessibility, false, files), (.fullDiskAccess, true, files)] {
            let mac = MadeUpMac(13)
            mac.disk = revoke ? true : nil; mac.files = [q]
            let e = await error { try await mac.change(p, revoke: revoke) }
            #expect(e?.message.contains("does not come to the front") == true && e?.hint?.contains("answer it") == true && mac.files == [q] && !mac.foreignPressed)
        }
    }

    @Test(arguments: PermissionRequest.systems) func aNewBuildGetsItAgain(os: Int) async throws {
        let mac = MadeUpMac(os)
        for n in 1...3 {
            // The switch stays on, but what it was given to is no more.
            mac.build = "cdhash H\"\(n)\""
            #expect(!mac.works)
            #expect(try await mac.change(.fullDiskAccess).changed && mac.works)
        }
        // With a certificate the requirement stays; only the switch goes off.
        mac.build = "anchor apple generic"
        _ = try await mac.change(.fullDiskAccess)
        mac.disk = false
        #expect(try await mac.change(.fullDiskAccess).changed && mac.works)
    }

    @Test(arguments: PermissionRequest.systems) func anExtensionIsAllowedAfterItWasAskedFor(os: Int) async throws {
        let mac = MadeUpMac(os)
        #expect(await error { try await mac.change(.systemExtension) }?.code == .permissionNotAsked)
        mac.ext = .waiting; mac.note = true
        let r = try await mac.change(.systemExtension)
        #expect(r.granted && r.changed && r.state == "activated enabled" && mac.ext == .on && !mac.note && mac.typed == 1)
        #expect(try await !mac.change(.systemExtension).changed)
        if os < 15 {
            #expect(await error { try await mac.change(.systemExtension, revoke: true) }?.message.contains("macOS \(os) has no switch") == true && mac.ext == .on)
        } else {
            #expect(try await mac.change(.systemExtension, revoke: true).state == "activated disabled" && mac.ext == .off)
            mac.lateNote = true
            #expect(try await mac.change(.systemExtension).changed && mac.ext == .on && !mac.note && mac.background)
        }
    }

    @Test func aFilterIsAllowed() async throws {
        let mac = MadeUpMac(27)
        #expect(await error { try await mac.change(.networkFilter) }?.code == .permissionNotAsked)
        mac.asksForFilter = true
        let r = try await mac.change(.networkFilter)
        #expect(r.changed && r.state == "enabled" && mac.filter == true && r.steps == ["Allow"])
        #expect(try await !mac.change(.networkFilter).changed)
        let off = try await mac.change(.networkFilter, revoke: true)
        #expect(off.state == "disabled" && off.steps == ["Disabled", "password"] && mac.filter == false)
        #expect(try await !mac.change(.networkFilter, revoke: true).changed)
        // Nobody asks again; the menu is the only way back.
        #expect(try await mac.change(.networkFilter).steps == ["Enabled", "password"] && mac.filter == true)
    }

    @Test func aMissingPasswordIsToldBeforeAnythingChanges() async throws {
        let mac = MadeUpMac(27)
        mac.password = false; mac.disk = false
        #expect(await error { try await mac.change(.fullDiskAccess) }?.code == .credentialNotFound)
        #expect(mac.disk == false && mac.typed == 0)
        // What is so already needs none.
        mac.control = true; mac.build = "anchor apple"
        #expect(try await !mac.change(.accessibility).changed)
    }

    @Test func anErrorTellsHowFarItCame() async throws {
        let mac = MadeUpMac(13)
        mac.rightPassword = false; mac.disk = false; mac.build = "anchor apple"
        let e = try #require(await error { try await mac.change(.fullDiskAccess) })
        #expect(e.code == .permissionNotChanged && e.message.contains("did not accept the password") && e.message.contains("remove the entry that was there → Add → password") && e.message.contains("On the screen: systempreferences"))
    }

    @Test(arguments: 1...6) func aBusySystemSettingsLosesNothing(from press: Int) async throws {
        for os in PermissionRequest.systems {
            let mac = MadeUpMac(os)
            mac.busy = press + 1
            #expect(try await mac.change(.fullDiskAccess).granted && mac.works)
        }
    }

    /// "X wants to install a helper tool": a password and Return would grant it.
    @Test(arguments: PermissionRequest.systems) func aQuestionOfSomebodyElseIsLeftAlone(os: Int) async throws {
        for p in [PermissionKind.fullDiskAccess, .systemExtension] {
            let mac = MadeUpMac(os)
            mac.foreign = "Probe wants to install a new helper tool."; mac.ext = .waiting; mac.disk = false
            let e = await error { try await mac.change(p) }
            #expect(e?.code == .permissionNotChanged && e?.message.contains("\"Probe wants to install a new helper tool.\"") == true)
            #expect(mac.typed == 0 && !mac.foreignPressed && mac.disk == false && mac.ext == .waiting)
        }
        // The words of macOS for this very permission, but macOS says above them who asks.
        let copied = MadeUpMac(os)
        copied.foreign = "System Extensions is trying to modify a System Extension."; copied.foreignName = "osascript"; copied.ext = .waiting
        #expect(await error { try await copied.change(.systemExtension) }?.message.contains("\"osascript\"") == true && copied.typed == 0 && !copied.foreignPressed)
        // A question of macOS that is known, but not about this.
        let mac = MadeUpMac(27)
        mac.filter = true; mac.foreign = "System Extensions is trying to modify a System Extension."
        #expect(await error { try await mac.change(.networkFilter, revoke: true) }?.message.contains("left alone") == true && mac.typed == 0 && mac.filter == true)
    }

    @Test func namesThatOnlyBeginTheSameAreNotMeant() async throws {
        let mac = MadeUpMac(27)
        mac.otherFilter = true
        #expect(await error { try await mac.change(.networkFilter) }?.code == .permissionNotAsked && !mac.foreignPressed)
        // The made-up list has a blocked "Probe Helper" before "Probe".
        let old = MadeUpMac(13)
        old.ext = .waiting
        #expect(try await old.change(.systemExtension).granted && !old.foreignPressed)
        old.ext = .waiting; old.allowsLost = 1
        #expect(try await old.change(.systemExtension).steps == ["Allow Probe", "password", "Allow Probe", "password"] && !old.foreignPressed)
    }

    /// macOS puts it into the list when an application only tries. The list tells nothing but the name.
    @Test func anEntryThatIsOffIsNotSwitchedOn() async throws {
        for os in PermissionRequest.systems {
            let mac = MadeUpMac(os); mac.disk = false; mac.build = "anchor apple"
            let r = try await mac.change(.fullDiskAccess)
            #expect(r.granted && mac.didReset && mac.works && !r.steps.contains("switch on") || os == 27 && r.granted && mac.didReset)
            // It belongs to another application, so taking away that of ours changes nothing.
            let other = MadeUpMac(os); other.disk = false; other.build = "anchor apple"; other.keeps = true
            #expect(await error { try await other.change(.fullDiskAccess) }?.message.contains("still there") == true && other.typed == 0 && other.disk == false)
        }
    }

    /// Its entry can only be made by macOS: the panel does not open what lies inside of an application. Seen on 13.6.
    @Test func theEntryOfAnExtensionIsSwitchedOn() async throws {
        let mac = MadeUpMac(13); mac.disk = false; mac.build = "anchor apple"; mac.ext = .on; mac.row = "ProbeExt"
        #expect(try await mac.change(.fullDiskAccess, app: "com.example.Probe.ext").steps == ["switch on", "password"] && !mac.didReset)
    }

    @Test(arguments: PermissionRequest.systems) func twoOfOneNameAreAnError(os: Int) async throws {
        let mac = MadeUpMac(os)
        mac.disk = false; mac.double = true; mac.build = "anchor apple"
        #expect(await error { try await mac.change(.fullDiskAccess) }?.message.contains("2 entries called Probe") == true && mac.typed == 0 && !mac.foreignPressed)
        mac.double = false; mac.twins = #"["/Applications/Old/Probe.app"]"#
        #expect(await error { try await mac.change(.fullDiskAccess) }?.message.contains("both called Probe") == true)
    }

    @Test func theGuestToolsAreNamedShortly() throws {
        func root(_ c: [Capability]) -> Hello { Hello(role: .root, version: "0.1.0", capabilities: c) }
        func meant(_ app: String, _ p: PermissionKind, _ h: Hello?, revoke: Bool? = nil) throws -> String { try PermissionMethods.guestTools(.init(permission: p, app: app, revoke: revoke), h).app }
        let id = "com.machscout.viyvm.guest-tools", new = root([.exec, .sharedAccess]), old = root([.exec])
        #expect(try meant("guest-tools", .fullDiskAccess, new) == id && meant("com.example.Probe", .fullDiskAccess, nil) == "com.example.Probe")
        // An entry that does nothing for commands is not given. The rest needs no newer tools.
        for app in ["guest-tools", id] { #expect { try meant(app, .fullDiskAccess, old) } throws: { ($0 as? ViyError)?.code == .toolsOutdated } }
        #expect(try meant("guest-tools", .accessibility, old) == id && meant("guest-tools", .fullDiskAccess, old, revoke: true) == id)
    }

    @Test func anEntryThatCantBeRemovedIsNotTakenForTheNewBuild() async throws {
        let mac = MadeUpMac(27)
        _ = try await mac.change(.fullDiskAccess)
        mac.build = "cdhash H\"2\""; mac.resets = false
        for _ in 1...2 { #expect(await error { try await mac.change(.fullDiskAccess) }?.message.contains("could not be removed") == true && !mac.works) }
        // Under another name it could still be there.
        mac.disk = nil
        #expect(await error { try await mac.change(.fullDiskAccess, revoke: true) }?.message.contains("could not tell") == true)
    }

    @Test(arguments: PermissionRequest.systems) func aNameMayBeInAnyAlphabet(os: Int) async throws {
        let mac = MadeUpMac(os)
        mac.called = "Δοκιμή Probe"
        let r = try await mac.change(.fullDiskAccess)
        #expect(r.granted && r.name == "Δοκιμή Probe" && r.steps.contains("choose /Applications/Δοκιμή Probe.app") && mac.works)
        #expect(try await mac.change(.fullDiskAccess, revoke: true).changed && !mac.works)
    }

    /// 27.3.1 showed no elements for some seconds after it had taken the path.
    @Test func aPanelThatIsBusyWithThePathIsWaitedFor() async throws {
        let mac = MadeUpMac(27)
        mac.silence = 0.2
        #expect(try await mac.change(.accessibility).granted && mac.control == true)
    }

    @Test func noKeysGoToAnotherApplication() async throws {
        let mac = MadeUpMac(27)
        mac.stubborn = true
        #expect(await error { try await mac.change(.fullDiskAccess) }?.message.contains("does not come to the front") == true && mac.sent.isEmpty)
    }

    @Test func meanwhileActionsAreRefused() throws {
        try PermissionMethods.refuse("vm.input")
        PermissionMethods.running = "Full Disk Access of a.b"; defer { PermissionMethods.running = nil }
        for m in ["vm.input", "vm.element_action", "vm.type_credential", "vm.permission"] { #expect(throws: ViyError.self) { try PermissionMethods.refuse(m) } }
        for m in ["vm.state", "vm.elements", "vm.screenshot", "vm.wait_for", "vm.exec", "vm.stop"] { try PermissionMethods.refuse(m) }
    }

    @Test func wrongRequests() async throws {
        #expect(await error { try await MadeUpMac(27).change(.accessibility, app: "com.example.None") }?.message.contains("There is no application") == true)
        #expect(await error { try await MadeUpMac(27).change(.accessibility, app: "a b") }?.code == .badRequest)
        #expect(await error { try await MadeUpMac(12).change(.accessibility) }?.message.contains("known for macOS 13, 14, 15, 26 and 27,") == true)
        #expect(SettingsGuide.all.map(\.version) == PermissionRequest.systems)
    }

    @Test func theListOfExtensionsIsRead() {
        let l = SystemExtensionList("""
        2 extension(s)
        --- com.apple.system_extension.network_extension (Go to 'System Settings')
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        *\t*\tT1\ta.b.ext (4.6.0/4.6.0)\tLuLu\t[activated enabled]
        \t\tT1\ta.b.ext (4.5.0/4.5.0)\tLuLu\t[terminated waiting to uninstall on reboot]
        --- com.apple.system_extension.endpoint_security
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        \t*\tT2\tc.d (1/1)\tOther One\t[activated waiting for user]
        """)
        #expect(l.items.count == 3 && l.of(["a.b.ext"]).map(\.version) == ["4.6.0/4.6.0"] && l.items[2].waits && l.items[2].name == "Other One")
        #expect(l.items[0].kind == "com.apple.system_extension.network_extension" && l.items[2].kind == "com.apple.system_extension.endpoint_security")
    }
}
