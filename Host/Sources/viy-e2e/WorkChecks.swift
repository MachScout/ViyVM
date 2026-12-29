import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// Commands, copies, waiting and the update of the guest tools.
func work(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("work", image))) { vm in
        // An image with older tools gets the new ones from the disk image.
        try vm.start(waitForGuest: true)
        let ax = try vm.status().accessibility == true
        _ = try vm.until("both parts", 10) { try vm.status().guest.count == 2 ? true : nil }
        try vm.checkCommands(); try vm.checkCopies(); try vm.checkWaiting(ax: ax); try vm.checkUpdate(ax: ax)
        try vm.stop()
    }
}

extension LiveVM {
    func sh(_ line: String, timeout: Double? = nil) throws -> ExecResult {
        try client.call("vm.exec", ExecRequest(shell: line, timeout: timeout), timeout: (timeout ?? 30) + 20).result.decode()
    }

    func checkCommands() throws {
        let who = try sh("id -un; pwd; [ $(id -u) -ge 500 ] && launchctl managername")
        guard who.status == 0, who.output.hasSuffix("Aqua\n"), who.output.contains("/Users/") else { throw Failure("the session: \(who)") }
        let long = try sh("head -c 3000000 /dev/zero | tr '\\0' x; head -c 2000000 /dev/zero | tr '\\0' y >&2; exit 4")
        guard long.status == 4, long.truncated, long.output.utf8.count == 1 << 20, long.errors.utf8.count == 1 << 20 else { throw Failure("long output: \(long.status) \(long.output.utf8.count) \(long.errors.utf8.count)") }
        // Children have to end with it, also when they ignore the polite signal.
        let slow = try sh("/bin/sh -c 'trap \"\" TERM; while :; do sleep 0.3; done' viy-child & sleep 300", timeout: 2)
        guard slow.timedOut else { throw Failure("no time limit: \(slow)") }
        guard try sh("sleep 0.5; pgrep -f viy-chil[d]").status == 1 else { throw Failure("a child outlived the time limit") }
        guard code({ _ = try client.call("vm.exec", ExecRequest(command: ["ls"])) }) == .badRequest else { throw Failure("a program without a path") }
        log("commands: ok")
    }

    private func copy(_ d: CopyRequest.Direction, _ host: URL, _ inVM: String, replace: Bool = false) throws -> Transfer.Sum {
        try client.call("vm.copy", CopyRequest(direction: d, hostPath: host.path, vmPath: inVM, replace: replace), timeout: 300).result.decode()
    }

    func checkCopies() throws {
        let files = FileManager.default, folder = files.temporaryDirectory.appending(path: "viy-e2e-\(getpid())")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let big = folder.appending(path: "big.bin")
        var bytes = Data(count: 64 << 20); bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        try bytes.write(to: big)
        let began = Date(), up = try copy(.toVM, big, "~/viy-copy.bin"), took = Date().timeIntervalSince(began)
        let there = try sh("shasum -a 256 ~/viy-copy.bin | cut -d' ' -f1; stat -f %Su ~/viy-copy.bin; id -un").output.split(separator: "\n")
        guard there.count == 3, up.sha256 == there[0], there[1] == there[2] else { throw Failure("copy to the VM: \(up), \(there)") }
        let back = folder.appending(path: "back.bin"), down = try copy(.fromVM, back, "~/viy-copy.bin")
        guard down.sha256 == up.sha256, try Data(contentsOf: back) == bytes else { throw Failure("copy from the VM differs") }
        log(String(format: "64 MiB to the VM in %.1f s, back in %.1f s", took, Date().timeIntervalSince(began) - took))
        guard code({ _ = try copy(.toVM, big, "~/viy-copy.bin") }) == .badRequest, code({ _ = try copy(.toVM, big, "/System/x") }) == .badRequest,
              code({ _ = try copy(.fromVM, folder.appending(path: "x"), "~/none") }) == .badRequest else { throw Failure("a wrong copy was not refused") }

        // An application stays whole. Not one of the system: their signatures only hold in their own place.
        let app = Programs.guestTools
        _ = try copy(.toVM, app, "~/Desktop/")
        guard try sh("codesign --verify --strict ~/Desktop/ViyGuestTools.app").status == 0 else { throw Failure("the application is damaged") }

        // No space: a small disk image fills up; the error says so and nothing is left behind.
        guard try sh("hdiutil create -quiet -size 20m -fs HFS+ -volname viysmall ~/small.dmg && hdiutil attach -quiet ~/small.dmg", timeout: 60).status == 0 else { throw Failure("no small disk") }
        do { _ = try copy(.toVM, big, "/Volumes/viysmall/big.bin"); throw Failure("64 MiB went into 20 MiB") } catch let e as ViyError {
            guard e.message.contains("No space") else { throw Failure("full disk: \(e)") }
        }
        guard try sh("ls -A /Volumes/viysmall | grep -c viy-").output == "0\n" else { throw Failure("a partial copy was left") }
        _ = try sh("hdiutil detach -quiet /Volumes/viysmall; rm -rf ~/small.dmg ~/viy-copy.bin ~/Desktop/ViyGuestTools.app")
        log("copies: ok")
    }

    private func wait(_ c: WaitCondition..., timeout: Double = 15, since: String? = nil) throws -> WaitResult {
        try client.call("vm.wait_for", WaitRequest(conditions: c, timeout: timeout, since: since), timeout: timeout + 30).result.decode()
    }

    func checkWaiting(ax: Bool) throws {
        // The keyboard has to work without any click of ours.
        guard try sh("echo 'Quarterly report' > ~/viy-wait.txt; open -a TextEdit ~/viy-wait.txt").status == 0 else { throw Failure("open failed") }
        let r = try wait(.init(.window, app: "TextEdit"), .init(.text, text: "Quarterly report"), .init(.app, app: "com.apple.TextEdit"), timeout: 25)
        guard r.satisfied, r.found.count == 3, let w = r.found[0].window else { throw Failure("TextEdit: \(r); screen in \(keepPicture())") }
        log(String(format: "window, text and application found after %.1f s", r.seconds))
        let f = w.frame
        try input(.click(x: f.x + f.width / 2, y: f.y + f.height / 2), .key("cmd+down"), .type("Zebra crossing"))
        guard try wait(.init(.text, text: "Zebra crossing")).satisfied else { throw Failure("typed text is not on the screen: \(keepPicture())") }
        if ax {
            guard try wait(.init(.window, title: "viy-wait"), .init(.element, value: "Zebra crossing")).satisfied else { throw Failure("title or element not found") }
        } else {
            for c in [WaitCondition(.window, title: "viy-wait"), .init(.element, name: "x")] where code({ _ = try wait(c) }) != .accessibilityNotGranted { throw Failure("\(c) without Accessibility") }
        }
        let before = try events().cursor
        try input(.key("cmd+s"), .wait(ms: 700), .key("cmd+w"), .wait(ms: 1500))
        // The event is over before the wait begins, and still counts from the cursor.
        guard try wait(.init(.event, app: "TextEdit", event: .windowClosed), since: before).satisfied else { throw Failure("the closed window was missed") }
        let no = try wait(.init(.event, app: "TextEdit", event: .windowClosed), timeout: 1)
        guard !no.satisfied, no.state != nil else { throw Failure("an old event counted: \(no)") }
        guard try wait(.init(.window, gone: true, app: "TextEdit")).satisfied else { throw Failure("the window is still there") }
        guard try sh("cat ~/viy-wait.txt").output.contains("Zebra crossing") else { throw Failure("the text was not saved") }
        try input(.key("cmd+q"))
        guard try wait(.init(.app, gone: true, app: "TextEdit")).satisfied else { throw Failure("TextEdit still runs") }
        log("waiting: ok")
    }

    func checkUpdate(ax: Bool) throws {
        let app = Programs.guestTools, files = FileManager.default
        func update(_ a: URL) throws -> VMStatus { try client.call("vm.update_tools", ["path": a.path], timeout: 240).result.decode() }
        let before = try sh("pgrep -x viy-guest-daemon ViyGuestTools | sort").output
        // A changed package, one signed by someone else, and something that is no application at all.
        let changed = files.temporaryDirectory.appending(path: "viy-changed-\(getpid()).app")
        try files.copyItem(at: app, to: changed); defer { try? files.removeItem(at: changed) }
        let script = changed.appending(path: "Contents/Resources/install.sh")
        try (String(contentsOf: script, encoding: .utf8) + "\ntouch /tmp/viy-bad\n").write(to: script, atomically: false, encoding: .utf8)
        for bad in [changed, URL(filePath: "/System/Applications/TextEdit.app"), changed.appending(path: "Contents/Resources")] {
            do { _ = try update(bad); throw Failure("\(bad.lastPathComponent) was installed") } catch let e as ViyError { log("refused \(bad.lastPathComponent): \(e.message.prefix(110))") }
        }
        guard try sh("pgrep -x viy-guest-daemon ViyGuestTools | sort; ls /tmp/viy-bad 2>/dev/null").output == before else { throw Failure("a refused package changed something") }
        let began = Date(), s = try update(app)
        guard s.guest.count == 2, s.accessibility == ax else { throw Failure("after the update: \(s)") }
        guard try sh("pgrep -x viy-guest-daemon ViyGuestTools | sort").output != before else { throw Failure("the old tools still run") }
        log(String(format: "tools updated in %.1f s, accessibility \(ax)", Date().timeIntervalSince(began)))
    }
}
