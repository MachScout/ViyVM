import Foundation
import ViyCore
import ViyProtocol

/// Commands and copies that macOS asks about or refuses, before and after `viy grant <vm> full_disk_access guest-tools`. TextEdit is the application
/// whose data is read, because macOS never asks about one without a certificate. `VIY_UPDATE=1` for an image with older guest tools.
@Sendable func consentChecks(_ home: Home, _ image: String) throws {
    let files = FileManager.default, user = try testAccount(home), folder = files.temporaryDirectory.appending(path: "viy-consent-\(getpid())")
    try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: folder) }
    // The account goes to a file of the check, never to the user's Keychain.
    let store = folder.appending(path: "accounts.json"), account = JSONValue.object(["macos:\(image)": .object(["login": .string(user.user), "password": .string(user.password.reveal())])])
    guard files.createFile(atPath: store.path, contents: try JSONEncoder().encode(account), attributes: [.posixPermissions: 0o600]) else { throw Failure("can't write the test accounts") }
    setenv("VIY_TEST_CREDENTIALS", store.path, 1)

    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("consent", image))) { vm in
        try vm.start(waitForGuest: true); try vm.waitDesktop()
        if ProcessInfo.processInfo.environment["VIY_UPDATE"] == "1" {
            _ = try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
            _ = try vm.until("both parts", 30) { try vm.status().guest.count == 2 ? true : nil }
        }
        func run(_ line: String, _ timeout: Double = 40, root: Bool = false) throws -> (r: ExecResult, seconds: Double) {
            let q = ExecRequest(shell: line, timeout: timeout, root: root ? true : nil), began = Date()
            let r: ExecResult = try vm.client.call(q.method, q, timeout: timeout + 15).result.decode()
            let seconds = Date().timeIntervalSince(began)
            vm.log(String(format: "%.1f s, exit %d: %@", seconds, r.status, line) + (r.asked.map { "\n    asked: \($0)" } ?? "") + (r.hint.map { "\n    hint: \($0)" } ?? ""))
            return (r, seconds)
        }
        func asked(_ line: String, within: Double) throws {
            let (r, seconds) = try run(line)
            guard r.timedOut, r.asked?.contains("ViyGuestTools") == true, r.hint?.contains("viy grant") == true, seconds < within else { throw Failure("no question was told: \(r)") }
        }
        func alive(_ line: String) throws {
            let (r, _) = try run(line)
            guard !r.timedOut, r.asked == nil, r.output.hasSuffix("alive\n") else { throw Failure("a command that does not wait was ended: \(r)") }
        }
        func grant(_ app: String, _ changed: Bool = true, revoke: Bool = false) throws {
            let r: PermissionResult = try vm.client.call("vm.permission", PermissionRequest(permission: .fullDiskAccess, app: app, revoke: revoke ? true : nil), timeout: PermissionRequest.patience).result.decode()
            vm.log(r.lines.joined(separator: "\n    "))
            guard r.granted != revoke, r.changed == changed else { throw Failure("\(app): granted \(r.granted), changed \(r.changed)") }
        }
        let tcc = "\"/Library/Application Support/com.apple.TCC/TCC.db\"", data = "~/Library/Containers/com.apple.TextEdit/Data"

        // Its sandbox comes with its first start.
        guard try run("open -a TextEdit; sleep 4; pkill -x TextEdit").r.status == 0 else { throw Failure("no TextEdit") }

        // The first question, one that is open already, and one that comes later.
        try asked("ls ~/Desktop", within: 20); try asked("ls ~/Desktop", within: 20); try asked("sleep 5; ls ~/Desktop", within: 30)
        do {
            _ = try vm.client.call("vm.copy", CopyRequest(direction: .fromVM, hostPath: folder.appending(path: "documents").path, vmPath: "~/Documents", replace: false), timeout: 60)
            throw Failure("Documents were copied without a question")
        } catch let e as ViyError {
            guard e.code == .consentNeeded, e.message.contains("ViyGuestTools") else { throw e }
            vm.log("a copy: \(e.message)")
        }

        // The questions stay on the screen, and nobody else is blamed for them.
        try alive("sleep 12; echo alive")
        try alive("read x < \(tcc); sleep 9; echo alive")
        let late = try run("sleep 60", 10).r
        guard late.timedOut, late.asked == nil, late.hint?.contains("ViyGuestTools") == true, late.hint?.contains("not known") == true else { throw Failure("a time limit under a question: \(late)") }
        func start(_ line: String) throws -> String { (try vm.client.call("vm.exec_start", ExecRequest(shell: line, background: true)).result.decode() as CommandState).id }
        func look(_ id: String, stop: Bool = false) throws -> CommandState { try vm.client.call("vm.exec_look", ExecRequest(id: id, stop: stop ? true : nil), timeout: 40).result.decode() }
        let waits = try start("ls ~/Desktop"), server = try start("sleep 300")
        _ = try vm.until("the question of a command in the background", 60) { try look(waits).asked?.contains("ViyGuestTools") == true ? true : nil }
        let other = try look(server)
        guard other.running, other.asked == nil, other.hint?.contains("not known") == true else { throw Failure("a question of another command: \(other)") }
        vm.log("in the background only the one that waits is told to wait")
        _ = try look(waits, stop: true); _ = try look(server, stop: true)

        // Refused without a question.
        let ssh = "systemsetup -setremotelogin on; systemsetup -getremotelogin", before = try run(ssh, root: true).r
        guard before.hint?.contains("full_disk_access guest-tools") == true, !before.output.contains("Remote Login: On") else { throw Failure("systemsetup before: \(before)") }

        // The commands don't get Accessibility from the application around them, and the user can't put another daemon there.
        let own = try run("/usr/local/libexec/viy-guest-daemon --ax-status").r
        guard own.output.contains("accessibility false") else { throw Failure("a command has Accessibility: \(own)") }
        let place = "/usr/local/libexec/ViyGuestTools.app"
        guard try run("touch \(place)/x || mv \(place) /tmp/x || mv \(place)/Contents/Resources/viy-guest-daemon /tmp/x").r.status != 0 else { throw Failure("the user can change the daemon") }

        try grant(PermissionRequest.guestTools)
        func open(_ what: String) throws {
            let all = try run("ls ~/Desktop ~/Documents ~/Downloads \(data) >/dev/null && sqlite3 -readonly \(tcc) 'select count(*) from access'").r
            guard all.status == 0, Int(all.output.trimmingCharacters(in: .whitespacesAndNewlines)) != nil else { throw Failure("\(what): \(all)") }
            let write = try run("defaults write com.apple.TextEdit ViyCheck -string yes && defaults read com.apple.TextEdit ViyCheck").r
            guard write.status == 0, write.output == "yes\n" else { throw Failure("\(what), defaults: \(write)") }
        }
        try open("after the grant")
        let after = try run(ssh, root: true).r
        guard after.output.contains("Remote Login: On") else { throw Failure("systemsetup after: \(after)") }
        _ = try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
        _ = try vm.until("both parts", 30) { try vm.status().guest.count == 2 ? true : nil }
        try open("after an update of the guest tools")

        // One on a volume of its own, linked in /Applications, and one that is not in /Applications.
        for app in ["com.apple.Safari", "com.apple.Terminal"] { try grant(app); try grant(app, revoke: true) }

        // That about controlling another application is not in the log, so it is told when the time is over. Last, because on macOS 13 it holds System Settings back.
        let control = try run("osascript -e 'tell application \"System Events\" to count processes'", 15).r
        guard control.timedOut, (control.asked ?? control.hint)?.contains("System Events") == true else { throw Failure("the question about control: \(control)") }
    }
}
