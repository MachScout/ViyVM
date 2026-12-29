import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// What the guest tells about windows, applications, menus and elements, on an application of the menu bar: `Examples/build-probe.sh` makes it,
/// VIY_PROBE says where it is when that is not the folder Examples of this place.
func sightChecks(_ home: Home, _ image: String) throws {
    let app = URL(filePath: ProcessInfo.processInfo.environment["VIY_PROBE"] ?? "Examples/.build/Probe.app"), id = "com.machscout.viyvm.probe", path = "/Applications/Probe.app"
    guard FileManager.default.fileExists(atPath: app.path) else { throw Failure("no \(app.path): run Examples/build-probe.sh first") }
    guard image.hasSuffix("-ax") else { throw Failure("\(image) has no Accessibility; take an image that ends in -ax") }

    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("sight", image))) { vm in
        // Asked for before there is any picture.
        let film = FileManager.default.temporaryDirectory.appending(path: "\(vm.name)-\(getpid()).mov")
        defer { try? FileManager.default.removeItem(at: film) }
        try vm.start()
        let asked = Date()
        let begun: RecordingInfo = try vm.client.call("vm.record_start", RecordingRequest(path: film.path)).result.decode()
        let answered = Date().timeIntervalSince(asked)
        vm.log(String(format: "recording accepted in %.1f s, %d pictures so far", answered, begun.frames))
        guard answered < 5 else { throw Failure("the answer took \(answered) s") }
        if begun.frames == 0 {
            guard try vm.events(since: nil, [.recordingStarted]).events.isEmpty else { throw Failure("recording.started came before a picture") }
        }
        let first = try vm.until("the first picture", 60) { try vm.events(since: nil, [.recordingStarted]).events.last }
        vm.log(String(format: "recording.started %.1f s after it was asked for", first.ts.timeIntervalSince(asked)))

        try vm.waitDesktop()
        _ = try vm.until("both parts", 60) { try vm.status().guest.count == 2 ? true : nil }
        try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
        _ = try vm.until("guest tools back", 30) { try vm.status().windows != nil ? true : nil }

        func wait(_ c: WaitCondition, _ seconds: Double = 10) throws -> WaitResult {
            let r: WaitResult = try vm.client.call("vm.wait_for", WaitRequest(conditions: [c], timeout: seconds), timeout: seconds + 30).result.decode()
            guard r.satisfied else { throw vm.failed("waited \(seconds) s in vain for \(c)") }
            return r
        }
        func click(_ t: ElementTarget) throws -> ElementInfo? {
            let r: InputResult = try vm.client.call("vm.input", ["actions": [InputAction.clickElement(t)]], timeout: 60).result.decode()
            vm.log("clicked \(r.steps?.first?.element?.line.told ?? "?")")
            return r.steps?.first?.element
        }
        /// What the application says that it was asked to do.
        func told(_ text: String) throws { _ = try vm.until("told \"\(text)\"", 5) { try vm.elements(.init(app: id)).all.contains { $0.identifier == "told" && $0.value?.string == text } ? true : nil } }

        try vm.client.call("vm.copy", CopyRequest(direction: .toVM, hostPath: app.path, vmPath: path, replace: true), timeout: 120)
        let before = try vm.status().apps ?? []
        guard try vm.exec("/usr/bin/open", path, "--args", "--menu-bar").status == 0 else { throw Failure("open \(path)") }

        // It has no Dock icon, runs, and is no reason to tell of the small helpers of macOS.
        _ = try wait(.init(.app, app: "Probe"), 20)
        _ = try wait(.init(.window, app: "Probe", title: "Menu Bar Probe"))
        let apps = try vm.status().apps ?? []
        vm.log("running: \(apps.map(\.name).joined(separator: ", "))")
        guard apps.count == before.count + 1, !apps.contains(where: { ["com.apple.controlcenter", "com.apple.Spotlight", "com.apple.dock"].contains($0.bundleID) }) else { throw Failure("too many applications") }

        // Names that differ only in their case.
        for name in ["cancel", "Cancel"] { guard try click(.init(name: name))?.name == name else { throw Failure("another button than \(name)") }; try told(name) }
        // Boxes without a name, by the text beside them.
        guard let list = try vm.elements(.init(app: id)).elements.filter({ $0.role == "CheckBox" || $0.isSwitch }) as [ElementInfo]?, Set(list.compactMap(\.label)) == ["Allow DNS", "Allow Simulator", "Learning Mode"] else {
            throw Failure("labels: \(try vm.elements(.init(app: id)).lines)")
        }
        guard try click(.init(name: "Allow Simulator"))?.role == "CheckBox" else { throw Failure("the text and not its box") }
        try told("Simulator on")
        // Boxes with words, whose frames go on after the words: only the box and the words take clicks.
        for (role, name) in [("RadioButton", "Once"), ("CheckBox", "Regex?")] {
            guard let f = try click(.init(role: role, name: name))?.frame else { throw Failure("no frame: \(name)") }
            try told(name)
            _ = try click(.init(name: "Cancel")); try told("Cancel")
            try vm.input(.click(x: f.x + f.width / 2, y: f.y + f.height / 2), .wait(ms: 500))
            vm.log("a click in the middle of \(name): \(try vm.elements(.init(app: id)).all.first { $0.identifier == "told" }?.value?.string == name ? "counts" : "does nothing")")
        }

        // Out of sight: in a scroll area of AppKit, and in one of SwiftUI, which offers nothing.
        for name in ["Row 25", "Row 40", "Row 2", "Item 25", "Item 40", "Item 2"] { _ = try click(.init(role: "Button", name: name)); try told(name) }

        // Equal buttons, told apart by the text of their row: in a table of AppKit and in a list of SwiftUI.
        for (name, row, text) in [("list", "curl", "list of curl"), ("list", "curl-b", "list of curl-b"), ("Open", "Kyiv", "Open Kyiv")] { _ = try click(.init(role: "Button", name: name, row: row)); try told(text) }
        do { _ = try click(.init(name: "list", row: "wget")); throw Failure("a row that is not there") } catch let e as ViyError where e.code == .elementNotFound {
            vm.log(e.message.replacing("\n", with: " | "))
            guard e.message.contains("Row with \"curl\"") else { throw Failure("the rows are not told") }
        }
        // A menu that is longer than the screen, with items above its edge, below it and in sight.
        for n in [3, 55, 30] {
            _ = try click(.init(id: "choices"))
            let began = Date()
            _ = try click(.init(role: "MenuItem", name: "Choice \(n)")); vm.log(String(format: "after %.1f s", Date().timeIntervalSince(began)))
            try told("Choice \(n)")
        }

        // The menu of its icon, while it has a window too.
        guard let icon = try vm.elements(.init(app: id)).all.first(where: { $0.role == "MenuBarItem" && $0.name == "Prb" })?.frame else { throw Failure("no icon in the menu bar: \(try vm.elements(.init(app: id)).lines)") }
        try vm.input(.click(x: icon.x + icon.width / 2, y: icon.y + icon.height / 2))
        _ = try vm.until("its menu in the scope screen", 8) { try vm.elements(.init(scope: .screen)).elements.contains { $0.role == "MenuItem" && $0.name == "Rules…" && ($0.frame?.width ?? 0) > 0 } ? true : nil }
        _ = try click(.init(role: "MenuItem", name: "Rules…", scope: .screen)); try told("Rules…")
        // A menu with submenus of an ordinary application, with its window: closed ones stay closed, or this would take many seconds.
        guard try vm.exec("/bin/sh", "-c", "echo x > /Users/Shared/viy-sight.txt; open -a TextEdit /Users/Shared/viy-sight.txt").status == 0 else { throw Failure("open TextEdit") }
        _ = try wait(.init(.window, app: "TextEdit"), 20); _ = try wait(.init(.app, active: true, app: "TextEdit"), 20)
        guard let file = try vm.elements(.init(scope: .menuBar)).elements.first(where: { $0.role == "MenuBarItem" && $0.name == "File" })?.frame else { throw Failure("no File menu") }
        try vm.input(.click(x: file.x + file.width / 2, y: file.y + file.height / 2))
        let began = Date()
        let items = try vm.until("the File menu in the scope screen", 8) { () -> [ElementInfo]? in
            let all = try vm.elements(.init(scope: .screen)).elements.filter { $0.role == "MenuItem" && ($0.frame?.width ?? 0) > 0 }
            return all.contains { $0.name?.hasPrefix("Save") == true || $0.name == "Duplicate" } ? all : nil
        }
        vm.log(String(format: "%d items in %.1f s, with submenus: ", items.count, Date().timeIntervalSince(began)) + items.filter { $0.states.contains("submenu") }.compactMap(\.name).joined(separator: ", "))
        guard Date().timeIntervalSince(began) < 5, items.contains(where: { $0.states.contains("submenu") }) else { throw Failure("submenus were read: \(items.map(\.line))") }
        try vm.input(.key("escape"), .wait(ms: 300))
        // By its ref, an element of a window behind is not clicked through the one in front.
        guard let behind = try vm.elements(.init(app: id)).elements.first(where: { $0.role == "Button" && $0.name == "cancel" }) else { throw Failure("no button behind TextEdit") }
        do { _ = try click(.init(ref: behind.ref)); throw Failure("clicked through TextEdit") } catch let e as ViyError where "\(e)".contains("covers it") { vm.log("\(e)".replacing("\n", with: " | ")) }
        _ = try vm.exec("/usr/bin/killall", "-9", "TextEdit")
        guard try vm.exec("/usr/bin/open", path).status == 0 else { throw Failure("open \(path) again") }
        _ = try click(.init(ref: behind.ref)); try told("cancel")

        // A modal panel lies in layer 8 and has a title.
        _ = try click(.init(name: "Add Rule…", scope: .screen))
        let panel = try wait(.init(.window, app: "Probe", title: "Add Rule")).found.first?.window
        guard let panel, panel.layer > 0 else { throw Failure("the panel: \(panel?.line ?? "none")") }
        _ = try vm.until("the panel has the focus", 5) { try vm.status().windows?.first { $0.id == panel.id }?.focused == true ? true : nil }
        vm.log(panel.line)
        _ = try click(.init(name: "Close")); try told("Close")

        // Two alerts that differ only in their place: the error tells which window each button is in.
        _ = try click(.init(name: "Alerts", scope: .screen))
        let alerts = try vm.until("both alerts with titles", 8) { () -> [WindowInfo]? in
            let all = try vm.status().windows?.filter { $0.title == "Probe Alert" && $0.layer > 100 } ?? []
            return all.count == 2 ? all : nil
        }
        do { _ = try click(.init(role: "Button", name: "Block", scope: .screen)); throw Failure("one of two was clicked") } catch let e as ViyError where e.code == .elementAmbiguous {
            vm.log(e.message)
            guard alerts.allSatisfy({ e.message.contains(" in \($0.id) Probe \"Probe Alert\"") }) else { throw Failure("the windows are not told") }
        }

        // The state must not become slow for that: each item of the menu bar is not asked.
        let times = try (0..<20).map { _ in let t = Date(); _ = try vm.status(); return Date().timeIntervalSince(t) * 1000 }.sorted()
        vm.log(String(format: "state: %.1f ms, slowest %.1f", times[10], times[19]))

        // It crashes, and macOS writes about it.
        let cursor = try vm.events().cursor
        _ = try click(.init(name: "Crash", scope: .screen))
        let crash = try vm.until("app.crashed", 60) { try vm.events(since: cursor, [.appCrashed]).events.first }
        vm.log(crash.line)
        guard crash.event.app?.bundleID == id, let details = crash.event.details, details.contains("EXC_"), let report = details.components(separatedBy: "report: ").last,
              try vm.exec("/bin/test", "-s", report).status == 0 else { throw Failure("the crash: \(crash)") }
        _ = try wait(.init(.app, gone: true, app: "Probe"))

        let info: RecordingInfo = try vm.client.call("vm.record_stop", timeout: 60).result.decode(), took = Date().timeIntervalSince(first.ts)
        vm.log("film: \(info.frames) pictures in \(info.seconds) s")
        guard abs(info.seconds - took) < 3, info.frames > 0 else { throw Failure("the film does not begin with its event: \(info), \(took) s") }
    }
}
