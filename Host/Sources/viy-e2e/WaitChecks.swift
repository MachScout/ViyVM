import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// Clicks by element and waits inside one `vm.input`; on an image without Accessibility only what works there.
func waitChecks(_ home: Home, _ image: String, _ times: Int) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("waits", image))) { vm in
        try vm.start(waitForGuest: true)
        @discardableResult func run(_ what: String, _ actions: InputAction...) throws -> InputResult {
            let began = Date(), r: InputResult = try vm.client.call("vm.input", ["actions": actions], timeout: actions.patience).result.decode()
            vm.log(String(format: "%@: %.1f s", what, Date().timeIntervalSince(began)))
            r.lines.forEach { vm.log("    \($0)") }
            return r
        }
        func refused(_ what: String, _ code: ViyError.Code, _ parts: [String], _ actions: InputAction...) throws {
            let began = Date()
            do { try vm.client.call("vm.input", ["actions": actions], timeout: actions.patience); throw Failure("\(what): nothing was wrong") } catch let e as ViyError {
                vm.log(String(format: "%@: refused after %.1f s: %@", what, Date().timeIntervalSince(began), "\(e)"))
                guard e.code == code, parts.allSatisfy(e.message.contains) else { throw Failure("\(what): expected \(code.rawValue) with \(parts)") }
            }
        }
        func button(_ name: String) -> InputAction { .clickElement(.init(role: "Button", name: name)) }
        func menu(_ bar: String, _ item: String) -> [InputAction] { [.clickElement(.init(role: "MenuBarItem", name: bar, scope: .menuBar)), .clickElement(.init(role: "MenuItem", name: item))] }

        // Nothing moves, then a terminal that never stops. Its lines have to differ each time, or the screen really is still. One program, not a loop in zsh: there
        // Ctrl+C was lost between two commands now and then, 2 times in 300 on a Mac without any VM.
        _ = try run("rest", .waitFor(.init(.still)))
        guard try vm.sh("open -a Terminal").status == 0 else { throw Failure("open failed") }
        try run("a window comes", .waitFor(.init(.app, active: true, app: "Terminal")), .waitFor(.init(.window, app: "Terminal")), .waitFor(.init(.still)),
                .type("perl -e '$|=1; while (1) { $i+=7; print \"$_\\n\" for $i..$i+40; select undef,undef,undef,0.1 }'\n"), .wait(ms: 500))
        guard try run("a screen that never rests", .waitFor(.init(.still), ms: 1500), .key("ctrl+c")).steps?[0].still == false else { throw Failure("it was called still") }
        guard try run("rest again", .waitFor(.init(.still))).steps?[0].still == true else { throw Failure("not still after it ended") }
        try refused("a window that never comes", .timeout, ["Action 1 of 2 failed. Nothing was done", "window Safari", "Terminal"], .waitFor(.init(.window, app: "Safari"), ms: 700), .key("a"))
        _ = try vm.sh("pkill -9 -x Terminal")

        guard try vm.status().accessibility == true else {
            try refused("an element without the permission", .accessibilityNotGranted, [], button("Save"))
            return try vm.stop()
        }
        // File of Finder holds more than items: a row of tags, for which macOS 13 takes the whole menu for a window with the focus. Without a window beneath it, and with one.
        let finder: InputResult = try vm.client.call("vm.input", ["actions": [.click(x: 640, y: 480), .waitFor(.init(.app, active: true, app: "Finder"))] + menu("File", "New Finder Window") + [.waitFor(.init(.window, app: "Finder")), .waitFor(.init(.still))]
                                                                 + menu("File", "Close Window") + [.waitFor(.init(.window, gone: true, app: "Finder"))]], timeout: 120).result.decode()
        vm.log("menus of Finder"); finder.lines.forEach { vm.log("    \($0)") }
        var slow: [Double] = []
        for n in 1...times {
            let name = "waits\(n)", began = Date()
            guard try vm.sh("open -a TextEdit").status == 0 else { throw Failure("open failed") }
            _ = try vm.client.call("vm.input", ["actions": [.waitFor(.init(.app, active: true, app: "TextEdit")), .key("cmd+n"), .clickElement(.init(role: "TextArea")), .type("Waits \(n)")] + menu("Format", "Wrap to Page")
                                              + menu("File", "Save…") + [.waitFor(.init(.element, role: "TextField", value: "Untitled")), .key("cmd+a"), .type(name), .key("cmd+shift+h"), button("Save"),
                                                 .waitFor(.init(.window, title: name)), .waitFor(.init(.still))]], timeout: 200)
            guard try vm.sh("cat ~/\(name).rtf").output.contains("Waits \(n)") else { throw Failure("round \(n): the file is wrong; screen in \(vm.keepPicture())") }
            slow.append(Date().timeIntervalSince(began))
            if n < times { _ = try vm.sh("pkill -9 -x TextEdit; rm ~/\(name).rtf; sleep 1") }
        }
        vm.log("rounds: " + slow.map { String(format: "%.1f", $0) }.joined(separator: " ") + " s")

        try refused("no such element", .elementNotFound, ["Button \"Nowhere\""], .clickElement(.init(role: "Button", name: "Nowhere"), ms: 500))
        // Two documents, so that each menu item is there once, but the close buttons twice.
        try run("two windows", .key("cmd+n"), .waitFor(.init(.window, title: "Untitled")), .waitFor(.init(.still)))
        try refused("several fit", .elementAmbiguous, ["elements fit"], .clickElement(.init(role: "CloseButton", scope: .screen)))
        try vm.stop()
    }
}
