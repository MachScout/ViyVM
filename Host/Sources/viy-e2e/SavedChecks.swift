import AppKit
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// Saving a VM with open work, going on from there, copies of the saved state, and what is refused.
func savedChecks(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("saved", image))) { vm in
        let session = "sysctl -n kern.bootsessionuuid"
        let copyName = LiveVM.name("saved2", image), file = try home.open(.vms, vm.name).savedState
        func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }
        func refused(_ what: String, _ code: ViyError.Code, _ body: () throws -> Void) throws {
            do { try body() } catch let e as ViyError where e.code == code { return vm.log("\(what): refused, \(e.message)") }
            throw Failure("\(what) was not refused")
        }
        func timed(_ what: String, _ body: () throws -> Void) throws { let t = Date(); try body(); vm.log(String(format: "%@: %.1f s", what, Date().timeIntervalSince(t))) }
        /// The same system, not a new boot, with the text still in the window, the right time, and a network.
        func check(_ v: LiveVM, _ words: String, boot: String) throws {
            guard try v.sh(session).output == boot else { throw Failure("the guest booted instead of going on") }
            try v.wait("the unsaved text", 10) { t in t.contains { $0.text.contains(words) } ? true : nil }
            func late() throws -> Double { Date().timeIntervalSince1970 - (Double(try v.sh("date +%s").output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) }
            _ = try v.until("clock", 5) { try abs(late()) < 2.5 ? true : nil }
            // After the first time macOS 13 asks for its address again, which takes about two seconds.
            _ = try v.until("network", 10) { try v.sh("curl -sS -m 8 -o /dev/null https://www.apple.com").status == 0 ? true : nil }
            // Only with the network its time service hears of a time, and 13.6 put the clock back then.
            for _ in 0..<16 { let l = try late(); guard abs(l) < 2.5 else { throw Failure("the clock was right and is \(Int(l)) s late now") }; usleep(500_000) }
        }

        try vm.start(waitForGuest: true); try vm.closeBackgroundAlert()
        // The images may have older tools, which can't set the clock.
        try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
        _ = try vm.until("guest tools back", 30) { try vm.status().windows != nil ? true : nil }
        let boot = try vm.sh(session).output
        let words = "Kept \(Int.random(in: 2222...9999)) apples"
        guard try vm.sh("open -a TextEdit").status == 0 else { throw Failure("open failed") }
        _ = try vm.until("TextEdit", 20) { try vm.status().activeApp?.name == "TextEdit" ? true : nil }
        try vm.input(.wait(ms: 1500), .type(words), .wait(ms: 500))

        try timed("save") { try home.stop(vm.name, save: true) }
        guard home.state(vm.name).state == .saved, exists(file) else { throw Failure("state after saving: \(home.state(vm.name))") }
        try home.clone(vm.name, to: copyName)
        defer { try? home.stop(copyName, force: true); try? home.deleteVM(copyName) }
        // Long enough for the clock to be wrong if nobody sets it.
        sleep(8)

        try timed("going on") { try vm.start(waitForGuest: true) }
        guard !exists(file) else { throw Failure("the state is still there while the VM runs") }
        try check(vm, words, boot: boot)
        try refused("the copy beside its original", .identityInUse) { try home.start(copyName, executable: LiveVM.viy) }

        // Keys still arrive, and it can be saved again. It was "and more" until a notification of macOS 27.4 ended with these words.
        try vm.input(.type(" and pears"))
        try vm.wait("the text typed after that", 10) { t in t.contains { $0.text.contains("pears") } ? true : nil }
        try home.stop(vm.name, save: true)
        try refused("an extra disk", .badRequest) { try vm.start(disks: [Programs.guestToolsDisk]) }
        guard exists(file) else { throw Failure("a refused start lost the state") }

        // The copy has the first moment, not the second.
        try home.start(copyName, executable: LiveVM.viy, waitForGuest: true)
        let copy = VMClientVM(home: home, name: copyName)
        guard try copy.sees(words), try !copy.sees("pears") else { throw Failure("the copy did not go on from its own moment") }
        vm.log("the copy goes on from its own moment")
        try home.stop(copyName, force: true)

        // Without the state it boots.
        try home.start(vm.name, executable: LiveVM.viy, fresh: true, waitForGuest: true)
        guard !exists(file) else { throw Failure("a fresh start kept the state") }
        guard try home.sh(vm.name, session).output != boot else { throw Failure("a fresh start went on") }
        vm.log("a fresh start boots")
        try home.stop(vm.name)
        guard home.state(vm.name).state == .stopped else { throw Failure("state after a shutdown: \(home.state(vm.name))") }
    }
}

/// Going on after this Mac has given the network of its VMs other addresses, which the guest does not notice. A VM with network
/// control has a network of its own, and while it runs the plain one gets other addresses. Needs both places.
func addressChecks(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("aside", image))) { aside in
        try withVM(LiveVM(home: home, image: image, name: LiveVM.name("address", image))) { vm in
            func online(_ seconds: Double) throws -> String {
                try vm.until("network", seconds) {
                    let r = try vm.sh("curl -sS -m 2 -o /dev/null https://www.apple.com && ipconfig getifaddr en0")
                    return r.status == 0 ? r.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
                }
            }
            try aside.start(network: true)
            try vm.start(waitForGuest: true)
            try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
            let before = try online(20)
            try home.stop(vm.name, save: true); vm.disconnect()
            try home.stop(aside.name, force: true)

            try vm.start(waitForGuest: true)
            let ready = Date(), after = try online(6)
            vm.log(String(format: "%@ became %@, and the network was there %.1f s after the guest", before, after, Date().timeIntervalSince(ready)))
            func network(_ a: String) -> [Substring] { a.split(separator: ".").dropLast() }
            guard network(before) != network(after) else { throw Failure("the network kept its addresses, so this checked nothing") }
        }
    }
}

/// A second VM of the scenario, read through its own client.
private struct VMClientVM {
    var home: Home, name: String
    func sees(_ words: String) throws -> Bool {
        let end = Date().addingTimeInterval(8)
        repeat {
            let client = try VMClient(home: home, vm: name, clientId: "viy-e2e")
            if let data = try client.call("vm.screenshot", ScreenshotRequest()).data, let image = NSBitmapImageRep(data: data)?.cgImage, try TextRecognizer.shared.read(image).contains(where: { $0.text.contains(words) }) { return true }
            usleep(500_000)
        } while Date() < end
        return false
    }
}

extension Home {
    fileprivate func sh(_ vm: String, _ command: String) throws -> ExecResult {
        try VMClient(home: self, vm: vm, clientId: "viy-e2e").call("vm.exec", ExecRequest(shell: command)).result.decode()
    }
}
