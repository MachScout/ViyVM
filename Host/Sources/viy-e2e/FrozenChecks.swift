import Foundation
import ViyCore
import ViyImageBuilder
import ViyProtocol

/// A picture of the screen that stands still is told and looked into, and one that is only at rest is not. VIY_QUIET=<seconds> is how long
/// the desktop is left alone, 30 without it, and half of that an application in full screen. The other screens get time for two questions
/// to the guest and for the pictures that have to come after them.
@Sendable func frozenChecks(_ home: Home, _ image: String) throws {
    let quiet = Double(ProcessInfo.processInfo.environment["VIY_QUIET"] ?? "") ?? 30, others = 15.0
    var kept: [String] = []
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("frozen", image))) { vm in
        let folder = try home.open(.vms, vm.name).frozen
        func sets() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        func log() throws -> String { try String(contentsOf: home.url.appending(path: "vms/\(vm.name)/run.log"), encoding: .utf8) }
        func told() throws -> Int { try log().components(separatedBy: "the picture of the screen has stood still").count - 1 }
        @discardableResult func root(_ line: String) throws -> String {
            let ask = ExecRequest(shell: line, root: true), r: ExecResult = try vm.client.call(ask.method, ask, timeout: 40).result.decode()
            guard r.status == 0 else { throw Failure("\(line): \(r)") }
            return r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func user(_ line: String) throws { let r = try vm.sh(line); guard r.status == 0 else { throw Failure("\(line): \(r)") } }
        /// Nobody touches it, and nothing may be told. The windows are the same after it, unless macOS itself changes them: `mayChange`.
        func rest(_ what: String, _ seconds: Double, mayChange: Bool = false) throws {
            func same(_ a: VMStatus, _ b: VMStatus) -> Bool { a.activeApp?.pid == b.activeApp?.pid && a.windows?.map(\.id) == b.windows?.map(\.id) }
            let before = try told()
            var first = try vm.status(), last = first
            // Windows still come and go for a moment after what was done before.
            for _ in 0..<10 { sleep(1); last = try vm.status(); if same(first, last) { break }; first = last }
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                sleep(2); last = try vm.status()
                if let f = last.frozen { throw Failure("\(what): said to stand still for \(f) s") }
            }
            guard try told() == before else { throw Failure("\(what): \(try log())") }
            guard mayChange || same(first, last) else { throw Failure("\(what): before \(first.lines), after \(last.lines)") }
            vm.log("\(what): \(Int(seconds)) s at rest, and nothing was told")
        }
        /// Stands still from `stop` to `goOn`, is told, looked into and told to be over.
        func freeze(_ what: String, lookedInto: Bool = true, _ stop: () throws -> Void, _ goOn: () throws -> Void) throws {
            let before = try told(), old = sets(), began = Date()
            func ends() throws -> Int { try log().components(separatedBy: "a new picture of the screen came after").count }
            let ended = try ends()
            do {
                try stop()
                let first = try vm.until("\(what): told", 40) { try vm.status().frozen }
                vm.log(String(format: "%@: told after %.1f s, for a picture %.1f s old", what, Date().timeIntervalSince(began), first))
                let info: ScreenshotInfo = try vm.client.call("vm.screenshot", ScreenshotRequest()).result.decode()
                guard let age = info.frozen, age >= first, try told() == before + 1 else { throw Failure("the picture says \(String(describing: info.frozen)), the log: \(try log())") }
                guard let new = sets().first(where: { !old.contains($0) }) else { throw Failure("nothing was kept") }
                kept.append(new)
                if lookedInto { try look(what, new) }
            } catch { try? goOn(); throw error }
            try goOn()
            _ = try vm.until("\(what): over", 15) { try vm.status().frozen == nil ? true : nil }
            guard try told() == before + 1, try ends() == ended + 1 else { throw Failure("the log: \(try log())") }
        }
        /// Everything that may tell why is there, also from the VM, which is looked into while it stands still.
        func look(_ what: String, _ set: String) throws {
            func text(_ name: String) -> String { (try? String(contentsOf: folder.appending(path: "\(set)/\(name)"), encoding: .utf8)) ?? "" }
            _ = try vm.until("\(what): looked into", 150) { text("about.txt").components(separatedBy: "stacks").count > 2 ? true : nil }
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: set).path).sorted()
            guard ["runner.txt", "vm.txt"].allSatisfy({ text($0).contains("Call graph:") }), files.contains(where: { $0.hasPrefix("graphics-") }), !files.contains(where: { $0.hasSuffix(".failed") }),
                  files.contains("screen.png"), text("guest.txt").contains("WindowServer"), text("mac.log").count > 100 else { throw Failure("\(files): \(text("about.txt"))") }
        }
        /// Processes on this Mac that draw for this VM and for no other.
        func graphics() throws -> [Int32] {
            guard let runner = Int32(try MacReadings.output("/usr/bin/pgrep", ["-f", " run \(vm.name)$"]).trimmingCharacters(in: .whitespacesAndNewlines)), let p = VMProcesses(runner: runner), !p.graphics.isEmpty
            else { throw Failure("the processes of the VM were not found") }
            return p.graphics
        }
        func standStill(_ what: String, lookedInto: Bool = true) throws {
            let all = try graphics()
            vm.log("graphics of the VM: \(all)")
            try freeze(what, lookedInto: lookedInto, { all.forEach { kill($0, SIGSTOP) } }, { all.forEach { kill($0, SIGCONT) } })
        }

        try vm.start(waitForGuest: true)
        if ProcessInfo.processInfo.environment["VIY_UPDATE"] == "1" { try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240) }
        _ = try vm.until("guest tools that can draw", 30) { try vm.status().guest["session"]?.capabilities.contains(.drawing) == true ? true : nil }
        try vm.closeBackgroundAlert()
        // Once on macOS 26 it never came. Without the clock nothing can be told of a guest that is silent.
        func clock() throws -> Data? { try vm.client.call("vm.screenshot", ScreenshotRequest(region: Rect(x: vm.status().display.width - 200, y: 0, width: 200, height: 24))).data }
        _ = try vm.until("the clock in the menu bar", 60) { () -> Bool? in
            var last = try clock()
            for _ in 0..<3 { Thread.sleep(forTimeInterval: 1.1); let next = try clock(); guard next != last else { return nil }; last = next }
            return true
        }
        try rest("the desktop with its clock", quiet)

        // The window server there, which the guest tools ask too: then they fall silent, as in the night when that was seen first.
        try freeze("a window server that stands still", { try root("kill -STOP $(pgrep -x WindowServer)") }, { try root("kill -CONT $(pgrep -x WindowServer)") })
        try rest("after that", 10)

        // It starts anew, and its items come back to the menu bar one after the other. macOS 27 has no windows for them.
        func items() throws -> [String] { try vm.status().windows?.filter { $0.app.name == "Control Center" }.map(\.id) ?? [] }
        let old = try items()
        try user("defaults write com.apple.menuextra.clock ShowSeconds -bool false; killall ControlCenter")
        _ = try vm.until("the menu bar", 30) { let new = try items(); return new.count >= old.count && !new.contains(where: old.contains) ? true : nil }
        try vm.input(.waitFor(WaitCondition(.still)))
        try rest("a clock without seconds", others)
        // What the guest tools draw must not close it.
        try vm.input(.click(x: 900, y: 600, button: .right))
        _ = try vm.until("a menu", 10) { try vm.status().windows?.contains { $0.layer == 101 } == true ? true : nil }
        try rest("an open menu", others)
        try vm.input(.key("escape"))
        try user("cp '/System/Library/Desktop Pictures/Solid Colors/Teal.png' /tmp/still.png && open -a Preview /tmp/still.png")
        _ = try vm.until("Preview", 30) { try vm.status().windows?.contains { $0.app.name == "Preview" && $0.title != nil } == true ? true : nil }
        try vm.input(.key("ctrl+cmd+f"))
        _ = try vm.until("full screen", 15) { let s = try vm.status(); return s.windows?.contains { $0.app.name == "Preview" && $0.frame == s.display && $0.title?.isEmpty == false } == true ? true : nil }
        try rest("an application in full screen", max(others, quiet / 2))
        try standStill("graphics that stand still in full screen")
        try rest("full screen after that", 10)

        if MacScreen.isLocked { vm.log("NOT CHECKED: a saved state, because the screen of this Mac is locked") } else {
            try home.stop(vm.name, save: true)
            try vm.start(waitForGuest: true)
            // macOS 15 and 26 show the corner for a quick note then, and take it away.
            try rest("going on from a saved state", others, mayChange: true)
            try standStill("graphics that stand still after a saved state", lookedInto: false)
        }

        // macOS 27 locks the screen with it.
        try root("pmset displaysleepnow")
        try rest("a display that is off", others, mayChange: true)
        try root("caffeinate -u -t 1")
        try vm.input(.key("ctrl+cmd+q"))
        _ = try vm.until("a locked screen", 10) { try vm.sh("ioreg -n Root -d1 | grep CGSSessionScreenIsLocked").status == 0 ? true : nil }
        try rest("a locked screen", others, mayChange: true)
        try root("defaults delete /Library/Preferences/com.apple.loginwindow autoLoginUser; killall loginwindow")
        _ = try vm.until("nobody logged in", 40) { try vm.status().guest["session"] == nil ? true : nil }
        try root("caffeinate -u -t 1")
        try rest("the login window", others)
        try vm.stop()
    }
    // It outlives the VM; what a check has made goes.
    let gone = kept.map { home.frozenFolder.appending(path: "\($0)-\(LiveVM.name("frozen", image))") }
    guard !gone.isEmpty, gone.allSatisfy({ FileManager.default.fileExists(atPath: $0.appending(path: "about.txt").path) }) else { throw Failure("not kept after the VM was deleted: \(gone.map(\.path))") }
    gone.forEach { try? FileManager.default.removeItem(at: $0) }
    print("what was found out was still there after the VM was deleted: \(kept)")
}
