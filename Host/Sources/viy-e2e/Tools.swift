import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// The test account of the images. Its password is only ever typed into a password prompt, never printed.
func testAccount(_ home: Home) throws -> GuestAccount { try GuestAccount(file: home.url.appending(path: "images/test-credentials.json")) }

/// Which macOS is in an image: 13, 14… Its name says nothing for sure.
func major(_ home: Home, _ image: String) throws -> Int? { try home.open(.images, image).meta.os.flatMap { Int($0.prefix { $0 != "." }) } }

typealias Ran = GuestDriver.Ran

extension LiveVM {
    func events(since: String? = nil, _ types: [EventType]? = nil) throws -> EventsPage {
        try client.call("vm.events", EventsRequest(since: since, limit: since == nil ? 1 : 1000, types: types)).result.decode()
    }
}

/// Guest tools without Accessibility: windows, events, commands, and shutdown when the app is gone.
func tools(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("tools", image))) { vm in
        let began = Date()
        try vm.start(waitForGuest: true)
        let ready = Date().timeIntervalSince(began)
        vm.log(String(format: "guest_ready in %.1f s", ready))
        try vm.waitDesktop()
        _ = try vm.until("both parts", 10) { try vm.status().guest.count == 2 ? true : nil }

        // The permission has to survive cloning, also into a machine with another ECID.
        let accessibility = try vm.status().accessibility
        guard accessibility == image.hasSuffix("-ax") else { throw Failure("accessibility is \(String(describing: accessibility)) in a clone of \(image)") }
        vm.log("accessibility \(accessibility!)")
        if accessibility == false, vm.code({ _ = try vm.elements() }) != .accessibilityNotGranted { throw Failure("elements without the permission") }
        let own = try vm.exec("/usr/local/libexec/viy-guest-daemon", "--ax-status")
        vm.log("a command of the daemon: \(own.output.trimmingCharacters(in: .newlines))")
        guard own.status == 0, own.output.contains("accessibility false"), !own.output.contains("uid 0") else { throw Failure("\(own)") }

        // One window: opened, moved, resized, closed; each told once and with the frame the window list shows.
        var cursor = try vm.events().cursor
        func news(_ what: String, _ type: EventType, _ seconds: Double = 6) throws -> VMEvent {
            let first = try vm.until(what, seconds) { try vm.events(since: cursor, [type]).events.first { $0.event.window == nil || $0.event.window!.app.name == "TextEdit" && $0.event.window!.layer == 0 } }
            usleep(700_000)
            let page = try vm.events(since: cursor), same = page.events.filter { $0.event.type == type && $0.event.window?.id == first.event.window?.id && $0.event.app == first.event.app }
            // A window that can't keep up with the mouse rests on its way, and each part of the way is told: the next one begins where this one ended.
            guard zip(same, same.dropFirst()).allSatisfy({ $1.event.from != nil && $1.event.from == $0.event.window?.frame }) else { throw Failure("\(what): told \(same.count) times") }
            vm.log("  events: \(page.events.map { "\($0.event.type.rawValue)[\($0.event.source.rawValue)]" }.joined(separator: " "))")
            cursor = page.cursor
            var whole = same.last!
            whole.event.from = same[0].event.from
            return whole
        }
        func window(_ id: String) throws -> WindowInfo? { try vm.status().windows?.first { $0.id == id } }

        let file = "/Users/Shared/viy-test.txt"
        guard try vm.exec("/usr/bin/touch", file).status == 0 else { throw Failure("can't write \(file)") }
        let opened = try vm.exec("/usr/bin/open", "-a", "TextEdit", file)
        guard opened.status == 0 else { throw Failure("open: \(opened)") }
        let w = try news("window opened", .windowOpened, 15).event.window!
        guard let listed = try window(w.id) else { throw Failure("\(w.id) is not in the window list") }
        vm.log("window \(listed.frame), title \(listed.title ?? "nil"), unavailable \(try vm.status().unavailable)")

        let f = listed.frame
        try vm.input(.drag(x: f.x + f.width / 2 + 80, y: f.y + 8, toX: f.x + f.width / 2 + 200, toY: f.y + 68))
        let moved = try news("window moved", .windowMoved).event
        guard moved.from == f, moved.window?.frame == (try window(w.id))?.frame, moved.window?.frame != f else { throw Failure("moved: \(moved)") }

        let g = moved.window!.frame
        try vm.input(.drag(x: g.x + g.width - 1, y: g.y + g.height - 1, toX: g.x + g.width - 101, toY: g.y + g.height - 81))
        let resized = try news("window resized", .windowResized).event
        guard resized.from == g, resized.window?.frame == (try window(w.id))?.frame else { throw Failure("resized: \(resized)") }

        try vm.input(.key("cmd+w"))
        let closed = try news("window closed", .windowClosed).event
        guard closed.confirmed == true, try window(w.id) == nil else { throw Failure("closed: \(closed)") }

        // What left the screen and can come back is not closed. Its application tells them apart, so this needs Accessibility.
        if accessibility == true {
            let before = cursor
            func open(_ n: Int) throws -> String {
                let r = try vm.exec("/bin/sh", "-c", "/usr/bin/touch /Users/Shared/viy-test\(n).txt; /usr/bin/open -a TextEdit /Users/Shared/viy-test\(n).txt")
                guard r.status == 0 else { throw Failure("open: \(r)") }
                return try news("window \(n) opened", .windowOpened, 15).event.window!.id
            }
            let minimized = try open(2)
            try vm.input(.key("cmd+m"))
            guard try news("window minimized", .windowHidden).event.window?.id == minimized else { throw Failure("not \(minimized) was minimized") }
            let hidden = try open(3)
            try vm.input(.key("cmd+h"))
            guard try news("application hidden", .windowHidden).event.window?.id == hidden else { throw Failure("not \(hidden) was hidden") }
            // Asked for the last time 3 s after a window left.
            usleep(3_500_000)
            let lost = try vm.events(since: before, [.windowClosed]).events.compactMap(\.event.window?.id).filter([minimized, hidden].contains)
            guard lost.isEmpty else { throw Failure("counted as closed: \(lost)") }
            _ = try vm.exec("/usr/bin/open", "-a", "TextEdit")
            guard try news("application shown", .windowShown).event.window?.id == hidden else { throw Failure("not \(hidden) came back") }
            vm.log("minimized and hidden windows did not count as closed")
        }
        try vm.input(.key("cmd+q"))
        _ = try news("app terminated", .appTerminated)

        // A second copy leaves the first alone.
        let second = try vm.exec("/Applications/ViyGuestTools.app/Contents/MacOS/ViyGuestTools")
        guard second.status == 0, second.errors.contains("already running") else { throw Failure("second copy: \(second)") }

        // The app dies: it comes back, and the hole in the events is told.
        guard try vm.exec("/usr/bin/pkill", "-9", "-x", "ViyGuestTools").status == 0 else { throw Failure("pkill failed") }
        _ = try vm.until("the app is back after a kill", 15) { try vm.events(since: cursor, [.eventsGap]).events.first }
        // Frozen, it answers nothing; the daemon still shuts the system down.
        guard try vm.exec("/usr/bin/pkill", "-STOP", "-x", "ViyGuestTools").status == 0 else { throw Failure("pkill failed") }
        _ = try vm.until("the frozen app counts as gone", 25) { try vm.status().guest["session"] == nil ? true : nil }
        let stopping = Date()
        try vm.stop()
        vm.log(String(format: "shutdown through the daemon in %.1f s", Date().timeIntervalSince(stopping)))

        // The design asks for 20 s. After 13 the login of macOS alone takes longer, and guest_ready waits until it no longer covers the screen. Told at the end: on a busy Mac everything else is still checked.
        let limit = try major(home, image) == 13 ? 20.0 : 40
        guard ready <= limit else { throw Failure(String(format: "all the rest is right, but guest_ready took %.1f s, more than %.0f", ready, limit)) }
    }
}
