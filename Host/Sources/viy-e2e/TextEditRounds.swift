import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// Open TextEdit, type, save, check the file: many times in one VM, through the same requests an agent has.
func textEdit(_ home: Home, _ image: String, _ times: Int) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("edit", image))) { vm in
        try vm.start(waitForGuest: true)
        // For comparing guest tools with each other.
        if let tools = ProcessInfo.processInfo.environment["VIY_TOOLS"] {
            try vm.client.call("vm.update_tools", ["path": tools], timeout: 240)
            _ = try vm.until("guest tools back", 30) { try vm.status().windows != nil ? true : nil }
        }
        // On 14.6.1 TextEdit opened under the picture of the login, and the name for the file got lost.
        try vm.waitDesktop()
        let ax = try vm.status().accessibility == true
        var wrong: [String] = []
        for n in 1...times {
            let began = Date(), name = "round\(n)", words = "Round \(n) saw \(Int.random(in: 2222...9999)) birds"
            func must(_ what: String, _ c: WaitCondition..., since: String? = nil) throws -> [WaitFound] {
                let r: WaitResult = try vm.client.call("vm.wait_for", WaitRequest(conditions: c, timeout: 20, since: since), timeout: 40).result.decode()
                guard r.satisfied else { throw Failure("round \(n), \(what): not in 20 s; screen in \(vm.keepPicture()); \(r.state?.lines.joined(separator: " | ") ?? "")") }
                return r.found
            }
            guard try vm.sh("open -a TextEdit").status == 0 else { throw Failure("open failed") }
            _ = try must("TextEdit in front", .init(.app, active: true, app: "TextEdit"), .init(.window, app: "TextEdit"))
            if ax {
                let area = try must("text area", .init(.element, role: "TextArea"))[0].element!
                _ = try vm.client.call("vm.element_action", ElementActionRequest(ref: area.ref, action: .focus))
            }
            try vm.input(.type(words))
            _ = try must("typed text", ax ? .init(.element, role: "TextArea", value: words) : .init(.text, text: words))
            try vm.input(.key("cmd+s"))
            // The sheet takes keys once its field is there.
            _ = try must("save sheet", ax ? .init(.element, role: "TextField", value: "Untitled") : .init(.text, text: "Where:"))
            try vm.input(.wait(ms: 300), .key("cmd+a"), .type(name), .key("cmd+shift+h"), .wait(ms: 300))
            if ax {
                let save = try must("save button", .init(.element, role: "Button", name: "Save"))[0].element!
                _ = try vm.client.call("vm.element_action", ElementActionRequest(ref: save.ref, action: .press))
            } else { try vm.input(.key("return")) }
            do { _ = try vm.until("saved", 8) { try vm.sh("cat ~/\(name).rtf").output.contains(words) ? true : nil } } catch {
                // The other rounds tell how often it happens, and the name on the disk tells what went wrong.
                let there = try vm.sh("ls ~ | grep -i rtf").output.split(separator: "\n").joined(separator: ", ")
                wrong.append("round \(n): \(there.isEmpty ? "no file" : there)"); vm.log("WRONG \(wrong.last!); screen in \(vm.keepPicture())")
                try vm.input(.key("escape")); _ = try vm.sh("pkill -9 -x TextEdit; rm -f ~/*.rtf; sleep 1")
                continue
            }
            try vm.input(.key("cmd+q"))
            _ = try must("TextEdit gone", .init(.app, gone: true, app: "TextEdit"))
            _ = try vm.sh("rm ~/\(name).rtf")
            vm.log(String(format: "round %d: %.1f s", n, Date().timeIntervalSince(began)))
        }
        try vm.stop()
        guard wrong.isEmpty else { throw Failure("\(wrong.count) of \(times) rounds: \(wrong.joined(separator: "; "))") }
    }
}

/// Puts the guest tools of this build into an image, through the update that users have too.
func refreshTools(_ home: Home, _ image: String) throws {
    let app = Programs.guestTools, new = image + ".new"
    guard !home.names(.images).contains(new) else { throw Failure("\(new) is left from an earlier run") }
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("refresh", image))) { vm in
        try vm.start(waitForGuest: true)
        let ax = try vm.status().accessibility
        let s: VMStatus = try vm.client.call("vm.update_tools", ["path": app.path], timeout: 240).result.decode()
        guard s.guest.count == 2, s.accessibility == ax else { throw Failure("after the update: \(s.lines)") }
        // Images of macOS 14 and 15 made before 2026-12-25 still sent analytics.
        try vm.stopAnalytics()
        try vm.closeBackgroundAlert(); try vm.waitForRest(); try vm.noWindows(); try vm.stop()
        try home.clone(vm.name, to: new, kind: .images)
        // The old image stays until the new one is there.
        let old = try home.bundleURL(.images, image), aside = home.folder(.images).appending(path: ".old-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: old, to: aside)
        try FileManager.default.moveItem(at: home.bundleURL(.images, new), to: old)
        try FileManager.default.removeItem(at: aside)
        vm.log("image \(image) has the new tools")
    }
}
