import Foundation
import Logging
import MCP
import Testing
import ViyCore
import ViyProtocol
@testable import ViyMCP

/// A VM that keeps events and remembers what it was asked.
private final class FakeVM: VMAccess, @unchecked Sendable {
    let lock = NSLock()
    var events: [EventType] = [], asked: [(method: String, params: JSONValue)] = [], answers: [String: JSONValue] = [:], run = "a", down = false, saved = false, recovery = false, closed: ViyError?
    /// Happens while the action itself runs.
    var during: [EventType] = []
    /// Happens while the person is asked about a build.
    var building: (() throws -> Void)?
    func allowBuilding(_ path: String, vm: String) throws -> @Sendable () throws -> Void { try building?(); down = moves == nil; return { [self] in if moves == true { throw ViyError(.notAllowed, "moved") } } }
    /// Whether the project was put elsewhere: that happens while the VM is asked again.
    var moves: Bool?

    func check() throws { if let closed { throw closed } }
    func list() -> [VMSummary] { [VMSummary(name: "img", kind: "image", state: "ready")] }
    func clone(_ source: String, to name: String, _ identity: IdentityChoice, state: Bool) throws {}
    func start(_ name: String, wait: Bool, fresh: Bool, network: Bool, recovery: Bool) throws { self.recovery = recovery; run = "b"; events = [.guestConnected]; down = false }
    func stop(_ name: String, force: Bool, save: Bool) throws { down = true; saved = save }
    func delete(_ name: String) throws -> String? { if name == "old" { return "The account stays." }; throw ViyError(.vmInUse, "It is running.", hint: "Stop it.") }
    func state(_ name: String) throws -> (state: VMState, error: ViyError?) { (down ? .stopped : .guestReady, nil) }
    func credentials() throws -> [CredentialSummary] { [.init(account: "mail", fields: ["login", "password"])] }

    func call(_ vm: String, _ method: String, _ params: JSONValue, timeout: Double) throws -> (result: JSONValue, data: Data?) {
        lock.lock(); defer { lock.unlock() }
        if down { throw ViyError(.vmNotRunning, "off") }
        if method == "vm.net_log", answers[method] == nil { throw ViyError(.networkControlOff, "off") }
        guard method == "vm.events" else {
            asked.append((method, params)); events += during; during = []
            if method == "vm.state", moves != nil, asked.count > 1 { moves = true }
            return (answers[method] ?? .object([:]), method == "vm.screenshot" ? Data([1, 2, 3]) : nil)
        }
        let r: EventsRequest = try params.decode(), after = r.since.flatMap { Int($0.split(separator: "-")[1]) }
        let all = events.enumerated().map { VMEvent(seq: UInt64($0.offset + 1), ts: Date(), event: GuestEvent($0.element, source: .host)) }.filter { r.types?.contains($0.event.type) ?? true }
        guard let after else { return (try JSONValue(encoding: EventsPage(events: all.suffix(r.limit!), cursor: "\(run)-\(events.count)", remaining: 0)), nil) }
        let rest = all.filter { $0.seq > after }, out = Array(rest.prefix(r.limit!))
        return (try JSONValue(encoding: EventsPage(events: out, cursor: "\(run)-\(rest.count > out.count ? Int(out.last!.seq) : events.count)", remaining: rest.count - out.count)), nil)
    }
}

private func texts(_ r: CallTool.Result) -> [String] { r.content.compactMap { if case .text(let t, _, _) = $0 { t } else { nil } } }

@Suite struct ToolTests {
    private let vm = FakeVM()
    private func tools() -> ToolCalls { ToolCalls(vm) }

    @Test func allToolsAreDescribed() {
        // Those with a file of their own have tests of their own.
        #expect(Set(ToolList.all.map(\.name)).subtracting(ToolList.files.flatMap { $0.all }.map(\.name)) == ["vm_list", "vm_clone", "vm_start", "vm_pause", "vm_stop", "vm_delete", "vm_state", "vm_changes", "vm_record", "vm_screenshot", "vm_input", "vm_elements", "vm_element_action", "vm_events", "vm_wait_for", "vm_credentials", "vm_type_credential", "vm_exec", "vm_copy", "vm_network", "vm_network_log", "vm_network_capture"])
        for t in ToolList.all {
            let schema = t.inputSchema.objectValue!, properties = schema["properties"]!.objectValue!
            #expect(t.description?.isEmpty == false && schema["type"] == "object")
            for r in schema["required"]?.arrayValue ?? [] { #expect(properties[r.stringValue!] != nil) }
        }
    }

    /// macOS asks about the disk with the VMs. An agent would only see that nothing comes back, or an empty list.
    @Test func aClosedFolderIsTold() {
        let t = tools()
        vm.closed = ViyError(.folderClosed, "macOS asks", hint: "Allow it.")
        for (name, a) in [("vm_list", [:]), ("vm_exec", ["vm": "v", "shell": "ls"])] as [(String, [String: Value])] {
            let r = t.run(name, a)
            #expect(r.isError == true && texts(r)[0].contains("folder_closed"), "\(name): \(texts(r))")
        }
        // The VMs of another Mac are not in this folder.
        #expect(!texts(t.run("vm_exec", ["vm": "studio/v", "shell": "ls"]))[0].contains("folder_closed"))
    }

    @Test func onlyTheProjectThatWasAllowedIsBuilt() throws {
        let p = FileManager.default.temporaryDirectory.appending(path: "viy-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: p) }
        func make(_ n: String) throws { try FileManager.default.createDirectory(at: p.appending(path: n), withIntermediateDirectories: true) }
        try make("My.xcodeproj")
        var s = VMStatus(name: "v", state: .guestReady, display: Rect(x: 0, y: 0, width: 1, height: 1), screenSource: nil)
        s.methods = ["vm.exec_secret"]; s.guest["root"] = GuestPart(Hello(role: .root, version: "1", os: "14.6", capabilities: [.background])); s.guest["session"] = GuestPart(Hello(role: .session, version: "1", os: "14.6"))
        vm.answers["vm.state"] = try JSONValue(encoding: s)
        // Looked for in the folder again, these would stand in the way. The VM is off by then, so nothing is built.
        vm.building = { try make("A.xcworkspace"); try make("B.xcworkspace") }
        let said = texts(tools().run("vm_debug_run", ["vm": "v", "project": .string(p.path), "scheme": "S"]))[0]
        #expect(said.contains("vm_not_running") && !said.contains("several projects"), "\(said)")
        // It is looked at again after everything that takes time, right before Xcode starts.
        vm.down = false; vm.moves = false; vm.building = nil; vm.asked = []
        let late = texts(tools().run("vm_debug_run", ["vm": "v", "project": .string(p.path + "/My.xcodeproj"), "scheme": "S"]))[0]
        #expect(late.contains("moved"), "\(late)")
    }

    @Test func noAgentHidesACommand() {
        #expect(tools().run("vm_exec", ["vm": "v", "shell": "ls", "background": true, "secret": true]).isError == true)
        #expect(!vm.asked.contains { ExecRequest.methods.contains($0.method) })
    }

    /// Each argument of a schema has to be one that the request really has.
    @Test func argumentsReachTheRunner() throws {
        let t = tools()
        func ask(_ name: String, _ a: [String: Value]) -> JSONValue? { _ = t.run(name, a.merging(["vm": "v"]) { x, _ in x }); return vm.asked.last?.params }
        vm.answers["vm.wait_for"] = .object(["satisfied": .bool(true), "seconds": .int(1), "found": .array([])])
        let c: Value = ["kind": "event", "gone": false, "active": true, "app": "a", "title": "t", "role": "r", "name": "n", "value": "v", "scope": "screen", "event": "menu.opened", "text": "x", "region": ["x": 1, "y": 2, "width": 3, "height": 4], "host": "h.com"]
        let wait: WaitRequest = try #require(ask("vm_wait_for", ["conditions": [c], "mode": "any", "timeout": 3, "since": "a-1"])).decode()
        #expect(wait.conditions == [WaitCondition(.event, gone: false, active: true, app: "a", title: "t", role: "r", name: "n", value: "v", scope: .screen, event: .menuOpened, text: "x", region: Rect(x: 1, y: 2, width: 3, height: 4), host: "h.com")] && wait.mode == .any && wait.timeout == 3 && wait.since == "a-1")
        let input = try #require(ask("vm_input", ["actions": [["action": "drag", "x": 1, "y": 2, "toX": 3, "toY": 4], ["action": "type", "text": "hi"], ["action": "scroll", "x": 1, "y": 1, "direction": "down"]]]))
        #expect(try input["actions"]?.decode() == [InputAction.drag(x: 1, y: 2, toX: 3, toY: 4), .type("hi"), .scroll(x: 1, y: 1, direction: .down, amount: 5)])
        let exec: ExecRequest = try #require(ask("vm_exec", ["shell": "ls", "timeout": 5])).decode(); #expect(exec.shell == "ls" && exec.timeout == 5)
        for m in ["vm.exec_start", "vm.exec_look"] { vm.answers[m] = try JSONValue(encoding: CommandState(id: "c1", running: true, seconds: 0)) }
        let back: ExecRequest = try #require(ask("vm_exec", ["shell": "ls", "background": true, "root": true])).decode(); #expect(back.background == true && back.root == true && back.timeout == nil && vm.asked.last?.method == "vm.exec_start")
        let look: ExecRequest = try #require(ask("vm_exec", ["id": "c1", "stop": true])).decode(); #expect(look.id == "c1" && look.stop == true && vm.asked.last?.method == "vm.exec_look")
        _ = ask("vm_exec", ["shell": "ls", "root": true]); #expect(vm.asked.last?.method == "vm.exec_root")
        let copy: CopyRequest = try #require(ask("vm_copy", ["direction": "from_vm", "hostPath": "~/a/", "vmPath": "~/b", "replace": true])).decode()
        #expect(copy.hostPath == NSHomeDirectory() + "/a/" && copy.vmPath == "~/b" && copy.replace == true && copy.direction == .fromVM)
        let act: ElementActionRequest = try #require(ask("vm_element_action", ["ref": "e", "action": "set_value", "value": 2])).decode(); #expect(act.value == .int(2))
        let type: TypeCredentialRequest = try #require(ask("vm_type_credential", ["account": "a", "field": "password", "ref": "e", "submit": true])).decode(); #expect(type.ref == "e" && type.submit == true)
        let shot: ScreenshotRequest = try #require(ask("vm_screenshot", ["maxWidth": 640])).decode(); #expect(shot.maxWidth == 640)
        let el: ElementsRequest = try #require(ask("vm_elements", ["scope": "menu_bar", "depth": 2, "limit": 9, "seconds": 1])).decode(); #expect(el.scope == .menuBar && el.limit == 9)
    }

    @Test func networkIsChangedAndLogged() throws {
        vm.answers["vm.net"] = try JSONValue(encoding: NetworkStatus(rules: NetworkRules(), open: 1, lookups: 2)); vm.answers["vm.net_set"] = vm.answers["vm.net"]
        let t = tools()
        #expect(texts(t.run("vm_network", ["vm": "v"]))[0].hasPrefix("no rules") && vm.asked.last?.method == "vm.net")
        _ = t.run("vm_network", ["vm": "v", "reset": true, "offline": false, "preset": "3g", "delay": 5, "loss": 1, "down": 9, "up": 8, "dnsDelay": 1, "dnsLoss": 2, "forcePlainDNS": true,
                                 "block": [["host": "a.com", "port": 443, "how": "drop"]], "dns": [["name": "b.com", "answer": "addresses", "addresses": ["1.2.3.4"]]], "remove": ["c.com"]])
        var c = NetworkChange(); c.reset = true; c.offline = false; c.preset = .threeG; c.delay = 5; c.loss = 1; c.down = 9; c.up = 8; c.dnsDelay = 1; c.dnsLoss = 2; c.forcePlainDNS = true
        c.block = [.init(host: "a.com", port: 443, how: .drop)]; c.dns = [.init(name: "b.com", answer: .addresses, addresses: ["1.2.3.4"])]; c.remove = ["c.com"]
        #expect(try vm.asked.last?.method == "vm.net_set" && vm.asked.last?.params.decode() == c)

        func log(_ cursor: String) throws { vm.answers["vm.net_log"] = try JSONValue(encoding: NetworkLogPage(connections: [.init(id: 1, proto: "tcp", host: "a.com", address: "1.2.3.4", port: 443, began: Date(), state: .open)], lookups: [], cursor: cursor, remaining: 0)) }
        func since() throws -> String? { try (vm.asked.last { $0.method == "vm.net_log" }!.params.decode() as NetworkLogRequest).since }
        try log("n-1"); #expect(texts(t.run("vm_network_log", ["vm": "v"]))[0].contains("a.com (1.2.3.4) port 443"))
        try log("n-2"); _ = t.run("vm_network_log", ["vm": "v", "host": "a.com"]); #expect(try since() == "n-1")
        _ = t.run("vm_network_log", ["vm": "v"]); _ = t.run("vm_network_log", ["vm": "v"]); #expect(try since() == "n-2")
        // What an action caused counts for the wait after it.
        try log("n-5"); _ = t.run("vm_input", ["vm": "v", "actions": []]); try log("n-9")
        vm.answers["vm.wait_for"] = .object(["satisfied": .bool(true), "seconds": .int(1), "found": .array([])])
        func waited() throws -> String? { _ = t.run("vm_wait_for", ["vm": "v", "conditions": [["kind": "connection", "host": "a.com"]]]); return try (vm.asked.last { $0.method == "vm.wait_for" }!.params.decode() as WaitRequest).networkSince }
        #expect(try waited() == "n-5"); #expect(try waited() == "n-9")
    }

    @Test func stateIsToldInLines() throws {
        var s = VMStatus(name: "v", state: .guestReady, display: Rect(x: 0, y: 0, width: 1280, height: 800), screenSource: nil)
        let app = AppInfo(pid: 1, name: "TextEdit"); s.activeApp = app; s.apps = [app]; s.accessibility = false; s.unavailable = ["title": "accessibility_not_granted"]; s.ip = "192.168.64.5"; s.ipSource = .guestTools
        s.windows = [WindowInfo(id: "w5", app: app, frame: Rect(x: 1, y: 2, width: 3, height: 4), layer: 0)]
        vm.answers["vm.state"] = try JSONValue(encoding: s)
        let text = texts(tools().run("vm_state", ["vm": "v"]))[0]
        for part in ["guest_ready", "1280×800", "Accessibility: no", "IP address: 192.168.64.5\n", "active: TextEdit", "running: TextEdit", "w5  TextEdit  1,2 3×4"] { #expect(text.contains(part), "\(part)") }
        #expect(vm.asked.contains { $0.method == "vm.state" && $0.params["address"] == .bool(true) })
        s.ipSource = .leases; #expect(s.lines.contains { $0.hasPrefix("IP address: 192.168.64.5, as given by its Mac") })
        // A picture of a window is cut to what is on the screen.
        #expect(try s.region(ofWindow: "w5") == Rect(x: 1, y: 2, width: 3, height: 4))
        s.windows![0].frame = Rect(x: -10, y: 700, width: 100, height: 200)
        #expect(try s.region(ofWindow: "w5") == Rect(x: 0, y: 700, width: 90, height: 100))
        #expect(throws: ViyError.self) { try s.region(ofWindow: "w6") }
    }

    @Test func stateSaysWhoIsLoggedInOnlyWhenItIsKnown() throws {
        var s = VMStatus(name: "v", state: .running, display: Rect(x: 0, y: 0, width: 1280, height: 800), screenSource: nil)
        s.unavailable = ["windows": "guest_not_connected"]
        func state() throws -> String { vm.answers["vm.state"] = try JSONValue(encoding: s); return texts(tools().run("vm_state", ["vm": "v"]))[0] }
        #expect(try state().contains("whether somebody is logged in is not known: no guest tools are connected"))
        s.guest["root"] = GuestPart(Hello(role: .root, version: "0.1.0"))
        #expect(try state().contains("is not known: the guest tools do not tell"))
        s.loggedIn = false
        #expect(try state().contains("nobody is logged in: macOS shows its login window") && state().contains("no windows: nobody is logged in"))
        s.loggedIn = true
        #expect(try state().contains("a user is logged in, but ViyGuestTools.app does not answer"))
        s.guest["session"] = GuestPart(Hello(role: .session, version: "0.1.0")); s.unavailable = [:]
        #expect(try !state().contains("logged in"))
    }

    @Test func newsIsToldOnceAndNothingIsLost() {
        let t = tools(); vm.events = [.appLaunched]
        // What was before the first call is not news; what the call causes is.
        vm.during = [.windowOpened]
        let first = texts(t.run("vm_input", ["vm": "v", "actions": []]))[1]
        #expect(first.contains("cursor a-2") && first.contains("window.opened") && !first.contains("app.launched"))
        #expect(texts(t.run("vm_state", ["vm": "v"]))[1] == "No new events; cursor a-2")
        vm.events += Array(repeating: .windowMoved, count: 50)
        let many = texts(t.run("vm_state", ["vm": "v"]))[1]
        #expect(many.components(separatedBy: "window.moved").count == 21 && many.contains("30 more") && many.contains("cursor a-22"))
        // A filter or an old cursor does not use up the news.
        #expect(texts(t.run("vm_events", ["vm": "v", "types": ["window.opened"]]))[0].hasPrefix("No new events"))
        #expect(texts(t.run("vm_events", ["vm": "v", "since": "a-0", "limit": 1])) .count == 1)
        #expect(texts(t.run("vm_events", ["vm": "v"]))[0].components(separatedBy: "window.moved").count == 31)
        #expect(texts(t.run("vm_events", ["vm": "v"]))[0] == "No new events; cursor a-52")
    }

    @Test func parallelAnswersShareTheNews() async {
        let t = tools(), v = vm
        _ = t.run("vm_state", ["vm": "v"]); v.events = Array(repeating: .windowMoved, count: 100)
        let told = await withTaskGroup(of: Int.self) { g in
            for _ in 0..<8 { g.addTask { texts(t.run("vm_state", ["vm": "v"]))[1].components(separatedBy: "window.moved").count - 1 } }
            return await g.reduce(0, +)
        }
        #expect(told == 100)
    }

    @Test func waitingCountsWhatWasNotShownYet() throws {
        let t = tools(); vm.events = [.appLaunched]
        _ = t.run("vm_input", ["vm": "v", "actions": []]); vm.events.append(.windowOpened)
        _ = t.run("vm_wait_for", ["vm": "v", "conditions": [["kind": "event", "event": "window.opened"]]])
        #expect(vm.asked.last?.params["since"] == .string("a-1"))
    }

    @Test func aNewStartBeginsAnew() {
        let t = tools(); vm.events = Array(repeating: .windowMoved, count: 5)
        _ = t.run("vm_state", ["vm": "v"])
        _ = t.run("vm_pause", ["vm": "v", "action": "pause"]); #expect(vm.asked.last?.method == "vm.pause")
        #expect(texts(t.run("vm_pause", ["vm": "v", "action": "resume"]))[0] == "v goes on." && vm.asked.last?.method == "vm.resume")
        #expect(t.run("vm_pause", ["vm": "v", "action": "stop"]).isError == true)
        #expect(texts(t.run("vm_stop", ["vm": "v"])) == ["Stopped v."])
        #expect(texts(t.run("vm_start", ["vm": "v", "recovery": true]))[0].contains("no guest tools") && vm.recovery)
        #expect(texts(t.run("vm_start", ["vm": "v"]))[0] == "Started v." && !vm.recovery)
        _ = t.run("vm_stop", ["vm": "v"])
        let s = texts(t.run("vm_start", ["vm": "v"]))
        #expect(s[1].contains("guest.connected") && s[1].contains("cursor b-1"))
    }

    @Test func errorsCarryCodeAndHint() {
        let t = tools()
        let r = t.run("vm_delete", ["vm": "v"])
        #expect(r.isError == true && texts(r) == [#"{"error":{"code":"vm_in_use","hint":"Stop it.","message":"It is running."}}"#])
        for (name, a, part) in [("vm_input", ["vm": "v", "actions": [["action": "fly"]]], "fly"), ("vm_input", ["vm": "v", "actions": [["action": "click", "x": 1]]], "y is missing"),
                                ("vm_screenshot", ["vm": "v", "max_width": 5], "maxWidth"), ("vm_state", [:], "vm is missing"), ("vm_exec", ["vm": "v", "timeout": "soon"], "timeout"),
                                ("vm_element_action", ["vm": "v", "ref": "e", "action": "press", "value": 1], "takes a value"), ("vm_clone", ["source": "a", "name": "b", "identity": "0xZZ"], "ECID"), ("vm_stop", ["vm": "v", "save": true, "force": true], "either save or force"),
                                ("vm_screenshot", ["vm": "v", "window": "w1", "region": ["x": 0, "y": 0, "width": 1, "height": 1]], "either")] as [(String, [String: Value], String)] {
            let r = t.run(name, a)
            #expect(r.isError == true && texts(r)[0].contains("bad_request") && texts(r)[0].contains(part), "\(name): \(texts(r))")
        }
    }

    @Test func aScreenshotIsAPicture() {
        vm.answers["vm.screenshot"] = try? JSONValue(encoding: ScreenshotInfo(stream: 1, width: 10, height: 5, region: Rect(x: 0, y: 0, width: 20, height: 10), scale: 0.5, source: "view"))
        let r = tools().run("vm_screenshot", ["vm": "v"])
        guard case .image(let d, let mime, _, _) = r.content.first else { Issue.record("\(r)"); return }
        #expect(d == Data([1, 2, 3]) && mime == "image/png" && texts(r)[0].contains(#""scale":0.5"#))
    }

    /// Nobody who sees only the picture can tell.
    @Test func thatAPictureIsOldIsSaidWithIt() throws {
        func picture(_ frozen: Double?) throws -> [String] {
            vm.answers["vm.screenshot"] = try JSONValue(encoding: ScreenshotInfo(stream: 1, width: 1, height: 1, region: Rect(x: 0, y: 0, width: 1, height: 1), scale: 1, source: "layer", frozen: frozen))
            return texts(tools().run("vm_screenshot", ["vm": "v"]))
        }
        #expect(try !picture(nil).contains { $0.contains("old") } && picture(42.3)[1].hasPrefix("the picture of the screen is 42 s old"))
        var s = VMStatus(name: "v", state: .guestReady, display: Rect(x: 0, y: 0, width: 1, height: 1), screenSource: nil)
        #expect(!s.lines.contains { $0.contains("old") })
        s.frozen = 7
        vm.answers["vm.state"] = try JSONValue(encoding: s)
        #expect(texts(tools().run("vm_state", ["vm": "v"]))[0].contains("the picture of the screen is 7 s old"))
    }

    @Test func longOutputIsShortened() {
        let r = ToolCalls.short(ExecResult(status: 0, output: "A" + String(repeating: "x", count: 100_000) + "Z", errors: "e"))
        #expect(r.output.count < 31_000 && r.output.hasPrefix("A") && r.output.hasSuffix("Z") && r.output.contains("left out") && r.errors == "e")
    }

    @Test func anActionTellsWhatItChanged() throws {
        var c = ScreenChanges(first: false, accessibility: true)
        c.windows = [.init(.appeared, WindowInfo(id: "w5", app: AppInfo(pid: 1, name: "Edit"), title: "Save", frame: Rect(x: 0, y: 0, width: 10, height: 10), layer: 0))]
        vm.answers["vm.changes"] = try JSONValue(encoding: c)
        let t = tools(), out = texts(t.run("vm_input", ["vm": "v", "actions": [["action": "key", "keys": "cmd+s"]], "changes": true]))
        #expect(out[0] == "Done." && out[1].contains("appeared: w5  Edit"))
        // The look before the action comes first, or there would be nothing to compare with.
        #expect(vm.asked.map(\.method) == ["vm.changes", "vm.input", "vm.changes"] && vm.asked[0].params["start"] == .bool(true))
        _ = t.run("vm_input", ["vm": "v", "actions": [["action": "key", "keys": "a"]]])
        #expect(vm.asked.count == 4)
    }

    @Test func waitsAndElementsReachTheRunner() throws {
        let t = tools()
        vm.answers["vm.input"] = try JSONValue(encoding: InputResult(steps: [.init(action: 1, seconds: 0.2, element: ElementInfo(ref: "e-1", depth: 3, role: "Button", name: "Save")), .init(action: 2, seconds: 0.6, still: true)]))
        let element: Value = ["name": "Save", "role": "Button", "id": "i", "value": "v", "scope": "screen"]
        let out = texts(t.run("vm_input", ["vm": "v", "actions": [["action": "click", "element": element], ["action": "wait", "for": ["kind": "still"], "ms": 3000]]]))
        #expect(out[0] == "Done.\naction 1, after 0.2 s: e-1 Button \"Save\"\naction 2, after 0.6 s: the screen is still")
        #expect(try vm.asked.last?.params["actions"]?.decode() == [InputAction.clickElement(.init(role: "Button", name: "Save", value: "v", id: "i", scope: .screen)), .waitFor(.init(.still), ms: 3000)])
        let bad = t.run("vm_input", ["vm": "v", "actions": [["action": "click", "name": "Save"]]])
        #expect(bad.isError == true && texts(bad)[0].contains("needs x and y, or an element"))
        // What an action may take is waited for.
        #expect([InputAction.waitFor(.init(.still), ms: 30_000), .wait(ms: 5000)].patience >= 95)
    }

    @Test func longPausesAreAnsweredWithAHintTwice() {
        let t = tools()
        func ask(_ ms: Int) -> Bool { texts(t.run("vm_input", ["vm": "v", "actions": [["action": "click", "x": 1, "y": 1], ["action": "wait", "ms": .int(ms)]]]))[0].contains("Hint: ") }
        #expect(!ask(500) && ask(1500) && ask(2500) && !ask(2500))
    }

    @Test func recordingAndPictureFiles() throws {
        let t = tools()
        _ = t.run("vm_record", ["vm": "v", "action": "start", "path": "~/a.mov"])
        #expect(vm.asked.last?.method == "vm.record_start" && vm.asked.last?.params["path"]?.string == NSHomeDirectory() + "/a.mov")
        #expect(t.run("vm_record", ["vm": "v", "action": "pause"]).isError == true)
        vm.answers["vm.screenshot"] = try JSONValue(encoding: ScreenshotInfo(stream: 0, width: 1, height: 1, region: Rect(x: 0, y: 0, width: 1, height: 1), scale: 1, source: "layer"))
        let file = FileManager.default.temporaryDirectory.appending(path: "viy-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(texts(t.run("vm_screenshot", ["vm": "v", "file": .string(file.path)]))[0].contains(file.lastPathComponent))
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
        // What is there stays.
        #expect(t.run("vm_screenshot", ["vm": "v", "file": .string(file.path)]).isError == true && t.run("vm_screenshot", ["vm": "v", "file": "a.png"]).isError == true)
    }
}

@Suite struct TransportTests {
    actor Fake: Transport {
        nonisolated let logger = Logger(label: "test")
        let stream: AsyncThrowingStream<Data, any Error>, input: AsyncThrowingStream<Data, any Error>.Continuation
        init() { (stream, input) = AsyncThrowingStream.makeStream() }
        func connect() async throws {}
        func disconnect() async {}
        func send(_ data: Data, options: TransportSendOptions) async throws {}
        func receive() -> AsyncThrowingStream<Data, any Error> { stream }
    }

    /// Time from the end of the input to the end of the stream.
    private func ending(_ requests: [String], answer: String?, patience: Duration = .seconds(20)) async throws -> Duration {
        let fake = Fake(), t = PatientTransport(fake, patience: patience), s = await t.receive()
        for r in requests { fake.input.yield(Data(r.utf8)) }
        fake.input.finish()
        let clock = ContinuousClock(), began = clock.now
        if let answer { Task { try await Task.sleep(for: .milliseconds(300)); try await t.send(Data(answer.utf8), options: .init()) } }
        for try await _ in s {}
        return clock.now - began
    }

    @Test func theEndWaitsForAnswers() async throws {
        let call = #"{"jsonrpc":"2.0","id":7,"method":"tools/call"}"#
        #expect(try await ending([call], answer: #"{"jsonrpc":"2.0","id":7,"result":{}}"#) >= .milliseconds(290))
        // Nothing open, or only something cancelled: no reason to wait.
        #expect(try await ending([#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#], answer: nil) < .seconds(5))
        #expect(try await ending([call, #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7}}"#], answer: nil) < .seconds(5))
        #expect(try await ending([call], answer: nil, patience: .milliseconds(200)) < .seconds(5))
    }
}
