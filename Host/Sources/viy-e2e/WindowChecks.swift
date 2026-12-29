import AppKit
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// The VM's window: who controls, what each may do, and that no usual way of closing stops the VM.
/// The person's events are made inside the VM's process, so this Mac's mouse and keyboard stay free and nothing pops up.
func windowChecks(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("window", image))) { vm in
        try vm.start(waitForGuest: true)
        let c = vm.client!
        func person(_ what: String, _ more: [String: JSONValue] = [:]) throws { try c.call("debug.person", .object(more.merging(["what": .string(what)]) { a, _ in a })) }
        func shell(_ s: String) throws -> String { (try c.call("vm.exec", ExecRequest(shell: s), timeout: 40).result.decode() as ExecResult).output }
        func status() throws -> VMStatus { try c.call("vm.state").result.decode() }
        func refused(_ what: String, _ body: () throws -> Void) throws {
            do { try body() } catch let e as ViyError where e.code == .personInControl { return }
            throw Failure("\(what) was not refused while the person controls")
        }
        func text(_ part: String) throws -> Bool { try vm.texts().contains { $0.text.contains(part) } }
        /// Points of the window for a pixel of the guest, at the size set below.
        func click(_ x: Double, _ y: Double, scale: Double = 1) throws { try person("click", ["x": .double(x * scale), "y": .double(y * scale)]) }

        _ = try shell("open -a TextEdit")
        try c.call("vm.wait_for", WaitRequest(conditions: [WaitCondition(.app, active: true, app: "TextEdit")], timeout: 20), timeout: 30)
        try vm.input(.wait(ms: 1500), .key("cmd+n"), .wait(ms: 1000), .type("Agent one "))
        try vm.wait("text of the agent", 8) { $0.contains { $0.text.contains("Agent one") } ? true : nil }

        // Watching: keys and clicks of the person go nowhere.
        for code in [7, 7, 7] { try person("key", ["code": .int(Int64(code))]) }
        usleep(700_000)
        guard try !text("xxx") else { throw Failure("a key of a person who only watches reached the VM") }
        func menuOpened(_ scale: Double) throws -> Bool {
            guard let t = try vm.texts(in: Rect(x: 0, y: 0, width: 640, height: 30)).first(where: { $0.text.contains("Format") }) else { throw Failure("no menu Format") }
            let r = t.text.range(of: "Format")!, at = Double(t.text.distance(from: t.text.startIndex, to: r.lowerBound)) + 3
            try click(t.frame.x + t.frame.width * at / Double(t.text.count), 12, scale: scale); usleep(700_000)
            return try text("Make Plain")
        }
        guard try !menuOpened(1) else { throw Failure("a click of a person who only watches reached the VM") }
        vm.log("watching: nothing reaches the VM")

        // Control: the person's keys arrive, the agent is refused, looking is allowed.
        try person("take")
        guard try status().personInControl == true else { throw Failure("no control") }
        for _ in 0..<3 { try person("key", ["code": .int(7)]) }
        try vm.wait("text of the person", 8) { $0.contains { $0.text.contains("xxx") } ? true : nil }
        try refused("input") { try vm.input(.type("no")) }
        try refused("exec") { _ = try shell("true") }
        try refused("stop") { try home.stop(vm.name, force: false) }
        try refused("copy to the VM") { try c.call("vm.copy", CopyRequest(direction: .toVM, hostPath: "/etc/hosts", vmPath: "~/hosts")) }
        let copy = FileManager.default.temporaryDirectory.appending(path: "viy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: copy) }
        try c.call("vm.copy", CopyRequest(direction: .fromVM, hostPath: copy.path, vmPath: "/etc/hosts"), timeout: 30)
        _ = try vm.screenshot()
        vm.log("control: the agent is refused, looking works")

        // A key held when control ends must not repeat for ever; the agent goes on after the event.
        let page: EventsPage = try c.call("vm.events", EventsRequest(limit: 1)).result.decode()
        try person("key_down", ["code": .int(16)])
        try person("release")
        let got: WaitResult = try c.call("vm.wait_for", WaitRequest(conditions: [WaitCondition(.event, event: .controlReleased)], timeout: 5, since: page.cursor), timeout: 10).result.decode()
        guard got.satisfied else { throw Failure("no event control.released") }
        usleep(1_500_000)
        try vm.input(.type(" two"))
        try vm.wait("text after the return", 8) { $0.contains { $0.text.contains("two") } ? true : nil }
        guard try !text("yyyy") else { throw Failure("a held key stayed down") }

        // Typing under way stops when the person takes over.
        let other = try VMClient(home: home, vm: vm.name, clientId: "viy-e2e-2"), long = String(repeating: "z", count: 200)
        nonisolated(unsafe) var outcome = "went on to the end"
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            do { try other.call("vm.input", ["actions": [InputAction.type(long)]], timeout: 60) } catch let e as ViyError { outcome = e.code.rawValue } catch {}
            done.signal()
        }
        usleep(1_000_000); try person("take")
        guard done.wait(timeout: .now() + 5) == .success, outcome == ViyError.Code.personInControl.rawValue else { throw Failure("typing under way: \(outcome)") }
        try person("release")
        vm.log("control given back: works")

        // Another size of the window: the same picture, and clicks land where they should.
        let whole = try vm.screenshot()
        for (w, h) in [(800.0, 500.0), (1000.0, 900.0)] {
            try person("size", ["width": .double(w), "height": .double(h)]); usleep(500_000)
            let shot = try vm.screenshot()
            guard shot.width == whole.width, shot.height == whole.height else { throw Failure("the picture is \(shot.width)×\(shot.height) in a window of \(w)×\(h)") }
            for menu in ["Format", "View"] {
                guard let t = try vm.texts(in: Rect(x: 0, y: 0, width: 640, height: 30)).first(where: { $0.text.contains(menu) }) else { throw Failure("no menu \(menu)") }
                // A line of several words: the place of the word in it.
                let r = t.text.range(of: menu)!, at = Double(t.text.distance(from: t.text.startIndex, to: r.lowerBound)) + Double(menu.count) / 2
                try vm.input(.click(x: t.frame.x + t.frame.width * at / Double(t.text.count), y: 12), .wait(ms: 700))
                let word = menu == "Format" ? "Make Plain" : "Zoom"
                guard try text(word) else { throw Failure("a click on \(menu) in a window of \(w)×\(h) opened something else; screen in \(vm.keepPicture())") }
                try vm.input(.key("escape"), .wait(ms: 300))
            }
        }
        try person("size", ["width": .double(640), "height": .double(400)]); try person("take")
        // The same click as while watching, and now it opens the menu.
        guard try menuOpened(0.5) else { throw Failure("the person's click in a small window went astray; screen in \(vm.keepPicture())") }
        try person("key", ["code": .int(53)])
        try person("release")
        vm.log("sizes of the window: picture and clicks are right")

        // No usual way of closing stops the VM.
        for how in ["close", "quit"] {
            try person("take"); try person(how); usleep(500_000)
            let s = try status()
            guard s.state == .guestReady, s.personInControl == false else { throw Failure("\(how): \(s.state.rawValue), control \(s.personInControl ?? false)") }
        }
        vm.log("close and quit: the VM goes on, control is given back")
        try person("take"); try home.stop(vm.name, force: false, person: true)
        vm.log("the person can stop it")
    }
}

/// Pictures of the window in each of its states, for looking at and for the documents: nothing on them belongs to a person.
func windowPictures(_ home: Home, _ image: String, to folder: URL) throws {
    try withVM(LiveVM(home: home, image: image, name: "test-checkout")) { vm in
        try vm.start(waitForGuest: true, network: true); try vm.waitDesktop()
        _ = try vm.exec("/usr/bin/open", "-a", "TextEdit")
        try vm.client.call("vm.wait_for", WaitRequest(conditions: [WaitCondition(.app, active: true, app: "TextEdit")], timeout: 20), timeout: 30)
        try vm.input(.wait(ms: 1500), .key("cmd+n"), .wait(ms: 1000), .type("Hello from a macOS virtual machine.\n\nAn agent has typed this text."), .wait(ms: 500))
        func person(_ what: String, _ more: [String: JSONValue] = [:]) throws { try vm.client.call("debug.person", .object(more.merging(["what": .string(what)]) { a, _ in a })) }
        func picture(_ name: String) throws {
            usleep(600_000)
            guard let png = try vm.client.call("debug.window").data else { throw Failure("no picture") }
            try png.write(to: folder.appending(path: "\(name).png"))
        }
        try person("size", ["width": .double(1000), "height": .double(625)]); try person("behind")
        try picture("watching"); try person("hint"); try picture("hint")
        try person("take"); try picture("controlling"); try person("refuse"); try picture("waiting"); try person("release")
        try vm.client.call("vm.net_set", ["preset": "3g"]); try picture("network")
        try person("gone")
    }
}
