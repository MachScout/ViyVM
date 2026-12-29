import AVFoundation
import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// The map of the screen, what is in front, what changed, and the film of all that.
func screenChecks(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("screen", image))) { vm in
        try vm.start(waitForGuest: true); try vm.waitDesktop()
        // Images may still have older guest tools.
        try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
        _ = try vm.until("guest tools back", 30) { try vm.status().windows != nil ? true : nil }
        let ax = try vm.status().accessibility == true
        vm.log("Accessibility: \(ax)")

        func map(all: Bool = false) throws -> VMStatus { try vm.client.call("vm.state", ["all": all]).result.decode() }
        func changes(_ wait: Double = 3, _ observer: String = "test") throws -> ScreenChanges {
            let c: ScreenChanges = try vm.client.call("vm.changes", ChangesRequest(observer: observer, wait: wait), timeout: 40).result.decode()
            vm.log("changes:"); for l in c.lines(limit: 6) { print("      \(l)") }
            return c
        }
        /// Until the change is told, which may take more than one answer.
        func told(_ what: String, _ fits: (ScreenChanges) -> Bool) throws { _ = try vm.until(what, 12) { fits(try changes()) ? true : nil } }
        func open(_ app: String) throws { guard try vm.exec("/usr/bin/open", "-a", app).status == 0 else { throw Failure("open \(app)") } }
        func of(_ app: String) -> (WindowInfo) -> Bool { { $0.app.name == app && $0.layer == 0 } }

        let film = FileManager.default.temporaryDirectory.appending(path: "\(vm.name)-\(getpid()).mov")
        defer { try? FileManager.default.removeItem(at: film) }
        try vm.client.call("vm.record_start", RecordingRequest(path: film.path))
        let filming = Date()
        guard vm.code({ try vm.client.call("vm.record_start", RecordingRequest()) }) == .badRequest else { throw Failure("two recordings at once") }

        let cursor = try vm.events().cursor
        guard try changes(0).first else { throw Failure("the first look was not the first") }
        guard try changes(0.3).isEmpty else { throw Failure("something changed on a quiet screen") }

        // A window comes, text is typed, a menu opens and closes.
        guard try vm.exec("/bin/sh", "-c", "echo old > /Users/Shared/viy-map.txt; open -a TextEdit /Users/Shared/viy-map.txt").status == 0 else { throw Failure("open") }
        try told("TextEdit told") { $0.windows.contains { $0.kind == .appeared && of("TextEdit")($0.window) } }
        _ = try vm.until("TextEdit in front", 10) { try vm.status().activeApp?.name == "TextEdit" ? true : nil }
        _ = try changes(1)
        try vm.input(.type("hello "))
        if ax { try told("typed text told") { $0.contents.contains { !$0.new && $0.changed.contains { if case .string(let s) = $0.after.value { s.lowercased().contains("hello") } else { false } } } } }
        try vm.input(.click(x: 180, y: 12))
        let menu = try vm.until("menu", 8) { try vm.status().windows?.first { $0.layer >= 100 && $0.isFloating } }
        vm.log("menu: \(menu.line)")
        if ax {
            let front = try vm.elements()
            guard let part = front.floating?.first(where: { $0.window?.id == menu.id }), part.elements.contains(where: { $0.role == "MenuItem" }), front.elements.contains(where: { $0.role == "TextArea" }) else {
                throw Failure("the open menu is not above the window: \(front.lines)")
            }
            try told("menu told") { $0.contents.contains { $0.new && $0.window?.id == menu.id } }
        } else { try told("menu told") { $0.windows.contains { $0.kind == .appeared && $0.window.id == menu.id } } }
        try vm.input(.key("escape"), .wait(ms: 300), .key("escape"))
        try told("menu gone") { $0.windows.contains { $0.kind == .gone && $0.window.id == menu.id } }

        // A small window goes under a large one: it leaves the map, and is there when all are asked for.
        try open("Calculator")
        let small = try vm.until("Calculator", 15) { try vm.status().windows?.first(where: of("Calculator")) }
        try open("Safari")
        let large = try vm.until("Safari", 25) { try vm.status().windows?.first(where: { of("Safari")($0) && $0.frame.width > 700 }) }
        _ = try vm.until("Safari in front", 10) { try vm.status().windows?.first(where: { $0.layer == 0 })?.id == large.id ? true : nil }
        let now = try map(), all = try map(all: true)
        vm.log("map:"); now.lines.forEach { print("      \($0)") }
        guard let hidden = all.windows?.first(where: { $0.id == small.id }) else { throw Failure("Calculator is lost") }
        if hidden.share == 0 {
            guard now.windows?.contains(where: { $0.id == small.id }) == false, (now.covered ?? 0) > 0 else { throw Failure("a covered window is in the map") }
        } else { vm.log("Calculator is not covered completely: \(hidden.line)") }
        guard let dock = now.windows?.first(where: { $0.app.name == "Dock" }), dock.overlay == true else { throw Failure("the Dock covers something: \(now.windows ?? [])") }

        // Minimized: not on the screen, but among all.
        try vm.input(.key("cmd+m"))
        let gone = try vm.until("minimized window among all", 10) { try map(all: true).windows?.first { $0.id == large.id && $0.onScreen == false } }
        vm.log("minimized: \(gone.line)")
        try open("Safari")
        _ = try vm.until("Safari back", 10) { try vm.status().windows?.contains { $0.id == large.id } == true ? true : nil }

        // A dialog above everything is read without being asked for.
        if ax {
            try vm.client.call("vm.exec", ExecRequest(shell: #"osascript -e 'tell application "Finder" to activate' >/dev/null 2>&1; nohup osascript -e 'display dialog "ViyVM asks" giving up after 25' >/dev/null 2>&1 &"#), timeout: 40)
            let front = try vm.until("dialog in front", 12) { let l = try vm.elements(); return l.all.contains { $0.name?.contains("ViyVM asks") == true || $0.value == .string("ViyVM asks") } ? l : nil }
            vm.log("dialog: " + (front.floating ?? []).compactMap { $0.window?.line }.joined(separator: "; ") + " | " + (front.window?.line ?? "-"))
            try vm.input(.key("escape"))
        }

        // An application that hangs holds up nobody: titles are remembered.
        func milliseconds(_ n: Int) throws -> (Double, Double) {
            var t: [Double] = []
            for _ in 0..<n { let b = ContinuousClock.now; _ = try map(); t.append(b.duration(to: .now) / .milliseconds(1)); usleep(50_000) }
            t.sort(); return (t[n / 2], t[n - 1])
        }
        let fine = try milliseconds(40)
        _ = try vm.exec("/usr/bin/killall", "-STOP", "Safari")
        defer { _ = try? vm.exec("/usr/bin/killall", "-CONT", "Safari") }
        let hung = try milliseconds(40), title = try vm.status().windows?.first { $0.id == large.id }?.title
        vm.log(String(format: "state: %.1f ms, slowest %.1f; with Safari hung %.1f ms, slowest %.1f; its title: ", fine.0, fine.1, hung.0, hung.1) + (title ?? "none"))
        guard hung.0 < 30 else { throw Failure("a hung application makes the answers slow") }
        if ax, title == nil { throw Failure("the title of the hung application is lost") }
        _ = try vm.exec("/usr/bin/killall", "-CONT", "Safari")

        // The film: as long as it took, and its last picture is what is on the screen.
        let last = try vm.texts().map(\.text)
        let info: RecordingInfo = try vm.client.call("vm.record_stop", timeout: 60).result.decode()
        let took = Date().timeIntervalSince(filming)
        vm.log("film: \(info.frames) frames in \(info.seconds) s, \((info.bytes ?? 0) / 1024) KB")
        guard abs(info.seconds - took) < 3, Double(info.frames) > info.seconds * 15 else { throw Failure("the film is too short: \(info), \(took) s") }
        let picture = try frame(of: film, at: info.seconds - 0.3), seen = Set(try TextRecognizer.shared.read(picture).map(\.text))
        guard picture.width == Int(now.display.width), last.filter(seen.contains).count * 2 > last.count else { throw Failure("the last picture of the film is another one: \(seen) and \(last)") }
        let types = try vm.events(since: cursor, [.recordingStarted, .recordingStopped]).events.map(\.event.type)
        guard types == [.recordingStopped], try vm.events(since: nil, [.recordingStarted]).events.count == 1 else { throw Failure("events of the recording: \(types)") }
    }
}

private func frame(of film: URL, at seconds: Double) throws -> CGImage {
    let g = AVAssetImageGenerator(asset: AVURLAsset(url: film)), done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var out: Result<CGImage, any Error> = .failure(Failure("no picture"))
    g.generateCGImageAsynchronously(for: CMTime(seconds: seconds, preferredTimescale: 600)) { image, _, error in
        out = image.map(Result.success) ?? .failure(error ?? Failure("no picture")); done.signal()
    }
    done.wait()
    return try out.get()
}
