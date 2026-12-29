import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyTest

func e(_ depth: Int, _ role: String, _ name: String? = nil, id: String? = nil, value: JSONValue? = nil, states: [String] = [], actions: [String] = [], at frame: Rect? = Rect(x: 10, y: 10, width: 20, height: 20), ref: String = "") -> ElementInfo {
    ElementInfo(ref: ref.isEmpty ? "r-\(role)-\(name ?? id ?? "")" : ref, depth: depth, role: role, name: name, identifier: id, value: value, states: states, actions: actions, frame: frame)
}

/// A machine made of answers.
final class FakeRunner: ViyTest.Runner, @unchecked Sendable {
    private let lock = NSLock()
    private var _lists: [ElementList], _calls: [(String, JSONValue)] = []
    var windows: [WindowInfo] = [], onAction: (@Sendable (ElementActionRequest) throws -> Void)?, wait: (@Sendable (WaitRequest) -> WaitResult)?, onType: ((String) -> String?)?, silent = false
    /// Each look takes the next list; the last one stays.
    init(_ lists: [ElementInfo]...) { _lists = lists.map { ElementList(elements: $0, app: AppInfo(pid: 5, name: "TextEdit", bundleID: "com.apple.TextEdit")) } }
    var lists: [ElementList] { get { lock.withLock { _lists } } set { lock.withLock { _lists = newValue } } }
    var calls: [(String, JSONValue)] { lock.withLock { _calls } }
    func inputs() throws -> [InputAction] { try calls.filter { $0.0 == "vm.input" }.flatMap { try $0.1["actions"]!.decode([InputAction].self) } }

    func call(_ method: String, _ params: JSONValue, timeout: Double) async throws -> (result: JSONValue, data: Data?) {
        lock.withLock { _calls.append((method, params)) }
        switch method {
        case "vm.elements":
            let r: ElementsRequest = try params.decode()
            let list = lock.withLock { _lists.count > 1 && r.ref == nil ? _lists.removeFirst() : _lists[0] }
            guard let ref = r.ref else { return (try JSONValue(encoding: list), nil) }
            let tree = Tree(list.elements)
            guard let i = tree.elements.firstIndex(where: { $0.ref == ref }) else { throw ViyError(.staleRef, "gone") }
            var part = ElementList(elements: [tree.elements[i]] + tree.inside(i).map { tree.elements[$0] })
            for n in part.elements.indices { part.elements[n].depth -= tree.elements[i].depth }
            return (try JSONValue(encoding: part), nil)
        case "vm.state":
            var s = VMStatus(name: "vm", state: .guestReady, display: Rect(x: 0, y: 0, width: 1000, height: 800), screenSource: nil)
            s.windows = windows; s.apps = [AppInfo(pid: 5, name: "TextEdit", bundleID: "com.apple.TextEdit")]; s.activeApp = s.apps![0]
            if silent { s.unavailable["windows"] = "timeout" }
            return (try JSONValue(encoding: s), nil)
        case "vm.events": return (try JSONValue(encoding: EventsPage(events: [], cursor: "r-7", remaining: 0)), nil)
        case "vm.element_action": try onAction?(params.decode()); return (try JSONValue(encoding: ElementActionResult(outcome: .unknown)), nil)
        case "vm.exec_root": return (try JSONValue(encoding: ExecResult(status: 0, output: "Call graph:", errors: "")), nil)
        case "vm.wait_for": return (try JSONValue(encoding: wait!(params.decode())), nil)
        case "vm.input":
            // The focused field takes the text, or what `onType` leaves of it.
            for case .type(let t) in try params["actions"]!.decode([InputAction].self) {
                let came = onType == nil ? t : onType!(t)
                lock.withLock { for i in _lists[0].elements.indices where _lists[0].elements[i].states.contains("focused") { _lists[0].elements[i].value = came.map { .string($0) } } }
            }
            return (.object([:]), nil)
        default: return (.object([:]), nil)
        }
    }
    var vm: VM { VM(name: "test-x", image: "img", os: .v(13, 6), runner: self, interval: 0.005, grace: 0.02) }
}

func message(_ body: () async throws -> Void) async -> String {
    do { try await body(); return "" } catch { return "\(error)" }
}

@Suite struct SearchTests {
    let window = [e(0, "Window", "Notes", id: "main"), e(1, "Group", id: "form"), e(2, "TextField", "E-mail", id: "email", value: .string("a@b")), e(2, "Button", "Save", id: "save"),
                  e(1, "Button", "Save", id: "other"), e(1, "CheckBox", "Remember me", value: .int(1)), e(1, "StaticText", value: .string("Ready")), e(0, "Window", "Other"), e(1, "Button", "Close", states: ["disabled"])]
    private func app(_ lists: [ElementInfo]...) -> App { FakeRunner(lists.first ?? window).vm.app("TextEdit") }

    @Test func everyMarkFinds() async throws {
        let a = app()
        #expect(try await a.button(id: "save").info(within: 0).name == "Save")
        #expect(try await a.element(id: "email").info(within: 0).text == "a@b")
        #expect(try await a.window(id: "main").group(id: "form").button("Save").info(within: 0).identifier == "save")
        #expect(try await a.window("Other").button().info(within: 0).name == "Close")
        #expect(try await a.window(containing: "ote").info(within: 0).identifier == "main")
        #expect(try await a.element(.checkBox, name: "Remember me", value: 1).info(within: 0).isOn == true)
        #expect(try await a.checkBox("Remember me").info(within: 0).isOn == true)
        #expect(try await a.text("Ready").info(within: 0).text == "Ready")
        #expect(try await a.element(.button) { $0.name?.hasPrefix("Clo") == true }.info(within: 0).states == ["disabled"])
        #expect(try await a.button("Save")[1].info(within: 0).identifier == "other")
        #expect(try await a.button("Save").first.info(within: 0).identifier == "save")
        #expect(try await a.button("Save").all().count == 2)
        #expect(try await a.link().all().isEmpty)
    }

    @Test func aNameIsWholeUnlessAPartIsAskedFor() async throws {
        #expect(await message { _ = try await app().button("Sav").info(within: 0) }.hasPrefix("No button \"Sav\" in TextEdit after 0 s.\nButtons there: \"Save\" #save, \"Save\" #other, \"Close\" [disabled]"))
        #expect(try await app().button(containing: "clos").info(within: 0).name == "Close")
    }

    @Test func messagesTellWhatIsThere() async throws {
        #expect(await message { _ = try await app().button("Save").info(within: 0) }.contains("Button \"Save\": 2 fit in TextEdit."))
        #expect(await message { _ = try await app().window(id: "Main").button("Save").info(within: 0) } == "No window with id \"Main\" in TextEdit after 0 s.\nWindows there: \"Notes\" #main, \"Other\"")
        #expect(await message { _ = try await app().window(id: "main").link("x").info(within: 0) }.contains("No link \"x\" inside window with id \"main\" (in TextEdit) after 0 s.\nNo links are there."))
        #expect(await message { _ = try await app().element(id: "_NS:34").info(within: 0) }.contains("macOS made up the identifier"))
        let f = FakeRunner(window); f.lists[0].app = nil
        #expect(await message { _ = try await f.vm.app("Notes").button("x").info(within: 0) } == "Notes is not running.")
    }

    @Test func errorsKnowTheirLine() async {
        let line = #line + 1
        await #expect { try await app().button("No").click(within: 0) } throws: { ($0 as? VMTestError)?.sourceLocation?.line == line }
    }

    @Test func anIncompleteListProvesNothing() async throws {
        let f = FakeRunner(window); f.lists[0].truncated = ["limit"]
        let a = f.vm.app("TextEdit")
        #expect(await message { _ = try await a.button(id: "save").info(within: 0) }.contains("the list of elements is incomplete (limit)"))
        #expect(await message { try await a.button(id: "no").expect(.gone, within: 0) }.contains("incomplete"))
        #expect(await message { try await a.button(id: "no").never(.exists, for: 0) }.contains("not all elements could be read"))
        // The first is certain, and what is inside a window can be read alone.
        #expect(try await a.button("Save").first.info(within: 0).identifier == "save")
        #expect(try await a.window(id: "main").button(id: "save").info(within: 0).name == "Save")
        f.lists[0].truncated = []; f.lists[0].unresponsive = [AppInfo(pid: 5, name: "TextEdit")]
        #expect(await message { try await a.button(id: "no").expect(.gone, within: 0) }.contains("did not answer everything"))
    }

    @Test func aDialogIsTheInnermostWindowWithTheText() async throws {
        let f = FakeRunner([e(0, "Window", "Doc", ref: "w"), e(1, "Sheet", ref: "s"), e(2, "StaticText", value: .string("“App” would like to access files")), e(2, "Button", "OK", ref: "ok"), e(1, "Button", "OK")])
        #expect(try await f.vm.dialog(containing: "would like to access").info(within: 0).ref == "s")
        #expect(try await f.vm.dialog(containing: "would like to access").button("OK").info(within: 0).ref == "ok")
        #expect(await message { _ = try await f.vm.dialog(containing: "nothing").info(within: 0) }.hasPrefix("No window with \"nothing\" in its text on the screen after 0 s."))
    }

    @Test func aRowIsKnownByItsText() async throws {
        func row(_ n: Int, _ text: String) -> [ElementInfo] { [e(1, "Row", ref: "r\(n)"), e(2, "StaticText", value: .string(text)), e(2, "Button", "list", ref: "b\(n)")] }
        let a = app([e(0, "Window", "Rules")] + row(1, "curl") + row(2, "curl-b"))
        #expect(try await a.row("curl").button("list").info(within: 0).ref == "b1")
        #expect(try await a.window("Rules").row(containing: "l-b").button().info(within: 0).ref == "b2")
        #expect(try await a.row()[1].info(within: 0).ref == "r2")
        #expect(await message { _ = try await a.row(containing: "curl").info(within: 0) }.hasPrefix("Row with \"curl\" in its text: 2 fit"))
        #expect(await message { _ = try await a.row("wget").button("list").info(within: 0) }.hasPrefix("No row with the text \"wget\""))
    }
}

@Suite struct ActionTests {
    private let win = Rect(x: 0, y: 30, width: 400, height: 300)
    private func info(_ id: String, _ app: String, _ frame: Rect, layer: Int = 0) -> WindowInfo { WindowInfo(id: id, app: AppInfo(pid: 5, name: app), title: "T", frame: frame, layer: layer) }
    private func list(_ button: ElementInfo...) -> [ElementInfo] { [e(0, "Window", "W", at: win, ref: "w")] + button }

    @Test func aClickWaitsUntilTheElementIsReady() async throws {
        let at = Rect(x: 100, y: 100, width: 40, height: 20), moving = Rect(x: 90, y: 100, width: 40, height: 20)
        let f = FakeRunner(list(), list(e(1, "Button", "OK", states: ["disabled"], at: at)), list(e(1, "Button", "OK", at: moving)), list(e(1, "Button", "OK", at: at)), list(e(1, "Button", "OK", at: at)))
        f.windows = [info("w1", "TextEdit", win)]
        try await f.vm.app("TextEdit").button("OK").click(within: 5)
        #expect(try f.inputs() == [.click(x: 120, y: 110)])
        // The place in the log of events is noted before the click.
        #expect(f.calls.last { $0.0 != "vm.input" }?.0 == "vm.events")
    }

    // A click looks at its element at least twice, to see that it does not move: the time has to be enough for that also on a busy Mac.
    @Test func whatIsCoveredOrOffIsNotClicked() async throws {
        let f = FakeRunner(list(e(1, "Button", "OK", at: Rect(x: 100, y: 100, width: 40, height: 20)), e(1, "Button", "Off", states: ["disabled"]), e(1, "Button", "Far", at: Rect(x: 100, y: 900, width: 40, height: 20))))
        f.windows = [info("w2", "Finder", Rect(x: 90, y: 90, width: 300, height: 100)), info("w1", "TextEdit", win)]
        let a = f.vm.app("TextEdit")
        #expect(await message { try await a.button("OK").click(within: 1) } == "Button \"OK\" in TextEdit: is covered by a window of Finder \"T\" (waited 1 s).")
        #expect(await message { try await a.button("Off").click(within: 0.05) }.contains("is still disabled"))
        #expect(await message { try await a.button("Far").click(within: 1) }.contains("outside the visible part"))
        #expect(try f.inputs().isEmpty)
        // A menu that opened from the window is a window of its own and no obstacle for its items.
        f.lists = [ElementList(elements: list(e(1, "PopUpButton", ref: "p"), e(2, "Menu", at: Rect(x: 90, y: 90, width: 100, height: 60), ref: "m"), e(3, "MenuItem", "One", at: Rect(x: 95, y: 95, width: 80, height: 20))), app: AppInfo(pid: 5, name: "TextEdit"))]
        // Items are left to the click by element: it waits until the menu has closed, and scrolls to one that lies beyond the edge of its menu.
        f.lists[0].elements.append(e(3, "MenuItem", "Two", at: Rect(x: 95, y: -45, width: 80, height: 20)))
        for name in ["One", "Two"] {
            try await a.menuItem(name).click(within: 1)
            guard case .clickElement(let t, .left, 1, [], nil)? = try f.inputs().last else { Issue.record("no click by element on \(name)"); return }
            #expect(t == ElementTarget(ref: "r-MenuItem-\(name)", scope: .screen))
        }
        #expect(try f.inputs().count == 2)
        // Anything else needs its place, and that is not known yet.
        #expect(await message { try await a.menuItem("Two").drag(to: a.menuItem("One"), within: 1) }.contains("outside the visible part of its menu"))
    }

    @Test func ofAWindowBeyondTheEdgeWhatIsOnTheScreenIsClicked() async throws {
        let frame = Rect(x: 900, y: 30, width: 400, height: 300)
        let f = FakeRunner([e(0, "Window", "W", at: frame, ref: "w"), e(1, "Button", "Half", at: Rect(x: 960, y: 100, width: 80, height: 20)), e(1, "Button", "Gone", at: Rect(x: 1010, y: 100, width: 80, height: 20))])
        f.windows = [info("w1", "TextEdit", frame)]
        try await f.vm.app("TextEdit").button("Half").click(within: 1)
        #expect(try f.inputs() == [.click(x: 980, y: 110)])
        #expect(await message { try await f.vm.app("TextEdit").button("Gone").click(within: 1) }.contains("outside the visible part"))
    }

    @Test func typingReplacesOrAppends() async throws {
        let f = FakeRunner(list(e(1, "TextField", id: "name", states: ["focused"])))
        f.windows = [info("w1", "TextEdit", Rect(x: 0, y: 0, width: 400, height: 300))]; f.lists[0].elements[0].frame = f.windows[0].frame
        let t = f.vm.app("TextEdit").textField(id: "name")
        try await t.type("note", within: 1); try await t.type("!", append: true, within: 1); try await t.type("", within: 1)
        #expect(try f.inputs() == [.key("cmd+a"), .type("note"), .key("cmd+down"), .type("!"), .key("cmd+a"), .key("delete")])
    }

    @Test func textThatDidNotComeIsTypedOnceMore() async throws {
        // What the field shows after each typing, and how many times it is typed.
        for (shows, times) in [([nil, "/Applications/Probe.app"], 2), (["ons/Probe.app", "/Applications/Probe.app"], 2), (["/APPLICATIONS/PROBE.APP"], 1), ([nil, nil], 2)] as [([String?], Int)] {
            let f = FakeRunner(list(e(1, "TextField", id: "path", states: ["focused"]))); var left = shows
            f.windows = [info("w1", "TextEdit", Rect(x: 0, y: 0, width: 400, height: 300))]; f.lists[0].elements[0].frame = f.windows[0].frame
            f.onType = { _ in left.removeFirst() }
            try await f.vm.app("TextEdit").textField(id: "path").type("/Applications/Probe.app", within: 1)
            #expect(try f.inputs().filter { if case .type = $0 { true } else { false } }.count == times, "\(shows)")
        }
    }

    @Test func aPressLooksAgainWhenTheElementTurnedIntoAnother() async throws {
        let f = FakeRunner(list(e(1, "Button", "OK", ref: "old")), list(e(1, "Button", "OK", ref: "new")))
        f.onAction = { if $0.ref == "old" { throw ViyError(.staleRef, "gone") }; if $0.action == .setValue { throw ViyError(.actionUnsupported, "no") } }
        try await f.vm.app("TextEdit").button("OK").press(within: 1)
        #expect(f.calls.filter { $0.0 == "vm.element_action" }.count == 2)
        #expect(await message { try await f.vm.app("TextEdit").button("OK").set("x", within: 0.1) }.contains("can't do this through Accessibility (set_value)"))
    }
}

@Suite struct ExpectTests {
    private func field(_ value: JSONValue?, _ states: [String] = []) -> [ElementInfo] { [e(0, "TextField", "Name", value: value, states: states)] }

    @Test func waitsUntilItIsSo() async throws {
        let f = FakeRunner([], field(nil), field(.string("abc")), field(.string("abc"), ["focused"]), [])
        let t = f.vm.app("TextEdit").textField("Name")
        try await t.expect(.exists, within: 1); try await t.expect(.value("abc"), within: 1); try await t.expect(.focused, within: 1); try await t.expect(.gone, within: 1)
        let g = FakeRunner(field(.string("abc"), ["disabled"])).vm.app("TextEdit").textField("Name")
        try await g.expect(.disabled, within: 0); try await g.expect(.value(containing: "BC"), within: 0)
        #expect(await message { try await g.expect(.value("x"), within: 0) } == "Field \"Name\" in TextEdit: its value is \"abc\", expected: \"x\" (waited 0 s).")
        #expect(await message { try await g.expect(.enabled, within: 0) }.contains("its state is [disabled], expected: enabled"))
        #expect(await message { try await g.expect(.gone, within: 0) }.contains("is still there after 0 s: \"Name\" = \"abc\" [disabled]"))
    }

    @Test func neverWatchesAllTheTime() async throws {
        let f = FakeRunner([], [], [], field(nil))
        #expect(await message { try await f.vm.app("TextEdit").textField("Name").never(.exists, for: 1) }.contains("should not have happened in 1 s, but did (is there): \"Name\""))
        try await FakeRunner([]).vm.app("TextEdit").textField("Name").never(.exists, for: 0.05)
        #expect(await message { try await FakeRunner([]).vm.app("TextEdit").textField("Name").never(.gone, for: 0.05) }.contains("it is gone"))
    }

    @Test func eventsCountSinceTheLastAction() async throws {
        let f = FakeRunner([])
        f.wait = { r in WaitResult(satisfied: r.since == "r-7" && r.conditions[0].event == .windowOpened, seconds: 0, found: []) }
        let vm = f.vm
        #expect(await message { try await vm.expect(.event(.windowOpened), within: 1) }.contains("Waited 1 s in vain for: the event window.opened."))
        try await vm.keys("cmd+n")
        try await vm.expect(.event(.windowOpened), within: 1)
        #expect(await message { try await vm.never(.event(.windowOpened), for: 1) }.contains("but did: the event window.opened"))
        #expect(Condition.gone(.app("X")).wait.gone == true && Condition.gone(.gone(.app("X"))).wait.gone == nil)
    }
}

@Suite struct SmallThings {
    @Test func slowAnswersDoNotUseUpTheTime() async throws {
        let vm = VM(name: "test-x", image: "img", os: .v(13, 6), runner: FakeRunner([]), interval: 0.005, grace: 3)
        // The first look takes longer than all the time there is, and a second one is still made.
        var looks = 0
        #expect(try await vm.poll(0.5) { () -> Bool? in looks += 1; if looks == 1 { try await Task.sleep(for: .seconds(1.6)) }; return looks > 1 ? true : nil } == true)
        // Silence is not counted, but not for ever.
        let clock = ContinuousClock(), began = clock.now
        let short = VM(name: "test-x", image: "img", os: .v(13, 6), runner: FakeRunner([]), interval: 0.005, grace: 0.3)
        #expect(try await short.poll(0.1, unsure: { true }) { () -> Bool? in nil } == nil)
        #expect((.milliseconds(380) ... .seconds(3)).contains(clock.now - began))
    }

    @Test func aPermissionOnAnUnknownVersionTouchesNothing() async throws {
        let runner = FakeRunner([])
        let vm = VM(name: "test-x", image: "img", os: .v(12, 7), runner: runner, interval: 0.005)
        #expect(await message { try await vm.grant(.fullDiskAccess, to: "a.b") } == "ViyTest does not know how to grant Full Disk Access on macOS 12.7: the way was checked only on 13, 14, 15, 26 and 27.")
        #expect(await message { try await vm.revoke(.accessibility, from: "a.b") }.hasPrefix("ViyTest does not know how to revoke Accessibility on macOS 12.7"))
        #expect(runner.calls.isEmpty)
    }

    @Test func versions() throws {
        #expect(OSVersion("27.3.1") == .v(27, 3, 1) && OSVersion("13.6")! < .v(14) && OSVersion("x") == nil && OSVersion("27")! >= .v(27))
        #expect("\(OSVersion.v(13, 6)) \(OSVersion.v(27, 3, 1))" == "13.6 27.3.1")
        #expect(Host.sameVersion("0.1.0", "0.1.4") && !Host.sameVersion("0.1.0", "0.2.0") && !Host.sameVersion("", "0.1.0"))
    }

    @Test func aPreparedImageKnowsItsInputs() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "viytest-\(UUID().uuidString)"), app = dir.appending(path: "My.app")
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("disk".utf8).write(to: dir.appending(path: "disk.img")); try Data("a".utf8).write(to: app.appending(path: "Contents/x"))
        let image = VMBundle(url: dir, config: VMConfig(hardwareModel: Data(), machineIdentifier: Data(), macAddress: "", cpuCount: 1, cpuCountMin: 1, memorySize: 1, memorySizeMin: 1), meta: VMMeta())
        func key(_ name: String = "n", _ version: String = "1") throws -> String { try VMImage.key(TestImage(image), name, [app], version) }
        let first = try key()
        #expect(try key() == first && key("m") != first && key("n", "2") != first)
        try Data("b".utf8).write(to: app.appending(path: "Contents/x"))
        let second = try key()
        #expect(second != first)
        try Data("new disk".utf8).write(to: dir.appending(path: "disk.img"))
        #expect(try key() != second)
        #expect(throws: VMTestError.self) { try VMImage.key(TestImage(image), "n", [dir.appending(path: "No.app")], "1") }
    }

    @Test func theImageComesFromTheEnvironment() { #expect(VMImage.fromEnvironment(default: "a").base == ProcessInfo.processInfo.environment["VIY_TEST_IMAGE"] ?? "a") }
}
