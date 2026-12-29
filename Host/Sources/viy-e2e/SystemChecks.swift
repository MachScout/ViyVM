import Foundation
import ViyCore
import ViyProtocol

/// Marks and changes of the system: a mark takes no more than ten seconds, macOS by itself shows nothing, an installer package and its removal
/// are told as they were, and all of that also with many files, after a restart, and in a copy of the VM. The installer is made here.
/// VIY_QUIET=<seconds> is how long macOS is left alone, 60 without it.
func systemChecks(_ home: Home, _ image: String) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "viy-system-\(getpid())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let package = try madeUpInstaller(folder)
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("system", image))) { vm in
        try vm.start(waitForGuest: true); try vm.waitDesktop()
        if try vm.status().guest["root"]?.capabilities.contains(.systemChanges) != true {
            guard vm.code({ _ = try vm.systemMark("clean") }) == .toolsOutdated else { throw Failure("older guest tools were not told as such") }
            _ = try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
            _ = try vm.until("both parts", 30) { try vm.status().guest.count == 2 ? true : nil }
        }
        // The first one reads a disk that nobody has read since the start.
        for name in ["cold", "clean"] {
            let m = try vm.systemMark(name)
            vm.log("mark \(name): " + m.lines.joined(separator: "\n    "))
            guard m.mark.seconds <= 10 else { throw Failure("the mark took \(m.mark.seconds) s, more than 10") }
            // Without Full Disk Access permissions are unknown. Everything else has to be known on every version of macOS.
            let unknown = m.unknown.filter { $0.area != .permissions }
            guard unknown.isEmpty else { throw Failure("unknown: \(unknown.map { "\($0.area.rawValue): \($0.why)" }.joined(separator: "; "))") }
        }
        // Looking may not make macOS ask the person whether the guest tools may see something.
        let asks = try vm.status().windows?.filter { ["UserNotificationCenter", "universalAccessAuthWarn", "SecurityAgent"].contains($0.app.name) } ?? []
        guard asks.isEmpty else { throw Failure("macOS asks something after a mark; picture in \(vm.keepPicture())") }
        guard vm.code({ _ = try vm.systemChanges("nope") }) == .markNotFound else { throw Failure("a mark that is not there was not told as such") }

        // macOS alone, then with an application of its own, and a file that is only written again.
        sleep(UInt32(ProcessInfo.processInfo.environment["VIY_QUIET"] ?? "") ?? 60)
        try vm.nothing("macOS alone", since: "clean")
        guard try vm.sh("open -a TextEdit; open -a Calculator; sleep 5; killall TextEdit Calculator").status == 0 else { throw Failure("open failed") }
        // These leave the most behind that does not say it is Apple's: folders in the Library, caches, the printing system.
        let own = ["Safari", "Photos", "Music", "TV", "News", "Shortcuts", "Photo Booth", "FaceTime", "Games", "Chess", "Print Center", "System Settings"].map { "open -g -a '\($0)'; sleep 2" }.joined(separator: "; ")
        _ = try vm.sh("(\(own)) 2>/dev/null; sleep 15", timeout: 120)
        try vm.root("cat /etc/hosts > /tmp/h && cat /tmp/h > /etc/hosts; rm /tmp/h")
        try vm.nothing("applications of macOS, and hosts written again", since: "clean")

        try vm.client.call("vm.copy", CopyRequest(direction: .toVM, hostPath: package.path, vmPath: "/tmp/", replace: true), timeout: 60)
        try vm.root("installer -pkg /tmp/\(package.lastPathComponent) -target /")
        // launchd, the port and background items come a moment later.
        let wanted: [(SystemChange.Kind, SystemArea, String)] = [
            (.added, .files, "/Applications/ViySystemCheck.app"), (.added, .files, "/Library/LaunchDaemons/\(checkID).daemon.plist"), (.added, .files, "/Library/PrivilegedHelperTools/\(checkID).daemon"),
            (.changed, .files, "/private/etc/hosts"), (.added, .daemons, "\(checkID).daemon"), (.added, .packages, checkID), (.added, .users, "_viycheck"), (.added, .ports, "tcp *:48123"),
        ]
        let a = try vm.until("everything that the installer did", 30) { () -> SystemChanges? in
            let a = try vm.systemChanges("clean")
            return wanted.allSatisfy { w in a.changes.contains { $0.kind == w.0 && $0.area == w.1 && $0.id == w.2 } } ? a : nil
        }
        vm.log(a.lines().joined(separator: "\n    "))
        guard let app = a[.files].first(where: { $0.id == "/Applications/ViySystemCheck.app" }), app.inside?.count == 303 else { throw Failure("the application is not told as one with 303 files") }
        guard a[.daemons].first?.facts["as"] == "root", a[.daemons].first?.facts["loaded"] == "yes" else { throw Failure("the daemon: \(a[.daemons])") }
        // Told by macOS in its own time and words, so it is shown and not demanded.
        if a[.backgroundItems].isEmpty { vm.log("NOTE: no background item was told for the daemon") }
        let strange = a.changes.filter { c in c.area != .backgroundItems && !wanted.contains { $0.1 == c.area && $0.2 == c.id } }
        guard strange.isEmpty else { throw Failure("also told:\n" + strange.map(\.line).joined(separator: "\n")) }
        let inside = try vm.systemChanges("clean", inside: "/Applications/ViySystemCheck.app")
        guard inside.changes.filter({ !$0.isFolder }).count == 303 else { throw Failure("inside of the application: \(inside.changes.count)") }

        // A restart changes nothing of that, and the mark is still there. So is a setting that was written right before it: macOS keeps the last ones
        // only in memory for some seconds.
        try vm.systemMark("installed")
        _ = try vm.sh("for i in 1 2 3 4; do defaults write -g ViySystemCheck -int $i; sleep 0.3; done")
        try vm.stop(); try vm.start(waitForGuest: true); try vm.waitDesktop()
        let setting = try vm.sh("defaults read -g ViySystemCheck").output
        guard setting == "4\n" else { throw Failure("the last setting before the stop was lost: \(setting)") }
        try vm.nothing("after a restart", since: "installed", remark: "started again")

        // Each by itself, so that one that did not work is seen here and not as a change that should be gone.
        for line in ["launchctl bootout system/\(checkID).daemon", "rm -rf /Applications/ViySystemCheck.app /Library/LaunchDaemons/\(checkID).daemon.plist /Library/PrivilegedHelperTools/\(checkID).daemon",
                     "sed -i '' /viycheck/d /etc/hosts", "pkgutil --forget \(checkID)"] { try vm.root(line) }
        // Only a program with Full Disk Access may delete a user. Where macOS refuses that to root, the user is what a removal leaves, and has to be told.
        let refused = try vm.asRoot("dscl . -delete /Users/_viycheck")
        if refused.status != 0 { vm.log("dscl may not delete a user: \(refused.errors.split(separator: "\n").last ?? "")") }
        try vm.only(refused.status == 0 ? [] : ["_viycheck"], "after the removal", since: "clean", 40)
        try vm.systemMark("removed")

        // A few hundred thousand files: the time, one line for them, and all of them in parts.
        try vm.root("mkdir -p /opt/viycheck && cd /opt/viycheck && for d in $(seq 1 200); do mkdir $d; (cd $d; seq -f 'f%g' 1 1000 | xargs touch); done")
        let many = try vm.systemMark("many")
        vm.log("mark with many files: " + many.lines[0])
        guard many.mark.files > 200_000, many.mark.seconds <= 10 else { throw Failure("many files: \(many.mark.files) in \(many.mark.seconds) s") }
        let short = try vm.systemChanges("removed")
        guard short.changes.count == 1, short.changes[0].inside?.count == 200_000 else { throw Failure("many files are told in \(short.changes.count) changes") }
        let all = try SystemChanges.whole(SystemChangesRequest(mark: "removed", all: true)) { try vm.client.call("vm.system_changes", $0, timeout: SystemMarkRequest.patience).result.decode() }
        guard all.changes.count == all.total, all.total == 200_201 else { throw Failure("all of them: \(all.changes.count) of \(all.total)") }

        // The marks go with a copy. Another machine may not look like a change.
        try vm.stop()
        try withVM(LiveVM(home: home, image: vm.name, name: LiveVM.name("system2", image))) { copy in
            try copy.start(waitForGuest: true); try copy.waitDesktop()
            try copy.nothing("in a copy", since: "many", remark: nil)
            try copy.stop()
        }
    }
}

private let checkID = "com.machscout.viyvm.system-check"

extension LiveVM {
    func asRoot(_ line: String) throws -> ExecResult {
        let r = ExecRequest(shell: line, timeout: 120, root: true)
        return try client.call(r.method, r, timeout: 140).result.decode()
    }
    func root(_ line: String) throws {
        let out = try asRoot(line)
        guard out.status == 0 else { throw Failure("as root, exit \(out.status): \(line)\n\(out.output.suffix(500))\(out.errors.suffix(500))") }
    }
    @discardableResult func systemMark(_ name: String) throws -> SystemMarkAnswer { try client.call("vm.system_mark", SystemMarkRequest(name: name), timeout: SystemMarkRequest.patience).result.decode() }
    func systemChanges(_ mark: String, inside: String? = nil) throws -> SystemChanges { try client.call("vm.system_changes", SystemChangesRequest(mark: mark, inside: inside), timeout: SystemMarkRequest.patience).result.decode() }

    /// Tells everything that is there when it should not be: that is what belongs into the lists of `SystemPlaces` and the readers.
    func nothing(_ what: String, since mark: String, remark: String? = nil, _ seconds: Double = 0) throws { try only([], what, since: mark, remark: remark, seconds) }
    /// Exactly these have come.
    func only(_ added: [String], _ what: String, since mark: String, remark: String? = nil, _ seconds: Double = 0) throws {
        let end = Date().addingTimeInterval(seconds)
        while true {
            let a = try systemChanges(mark)
            if a.changes.map(\.id) == added, a.changes.allSatisfy({ $0.kind == .added }) {
                if let remark, !a.remarks.contains(where: { $0.contains(remark) }) { throw Failure("\(what): no note about \"\(remark)\": \(a.remarks)") }
                return log("\(what): \(added.isEmpty ? "nothing changed" : "only these are left: \(added.joined(separator: ", "))")\(a.remarks.map { "; \($0)" }.joined())")
            }
            guard Date() < end else { throw Failure("\(what), but:\n" + a.lines().joined(separator: "\n")) }
            sleep(1)
        }
    }
}

/// An installer package: an application of 303 files, a helper, a daemon that listens on a port, a user, a line in hosts.
private func madeUpInstaller(_ folder: URL) throws -> URL {
    let files = FileManager.default, root = folder.appending(path: "root"), scripts = folder.appending(path: "scripts"), out = folder.appending(path: "ViySystemCheck.pkg")
    func write(_ path: String, _ text: String, in base: URL, run: Bool = false) throws {
        let u = base.appending(path: path)
        try files.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard files.createFile(atPath: u.path, contents: Data(text.utf8), attributes: [.posixPermissions: run ? 0o755 : 0o644]) else { throw Failure("can't write \(u.path)") }
    }
    let plist = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict>%@</dict></plist>\n"
    try write("Applications/ViySystemCheck.app/Contents/Info.plist", String(format: plist, "<key>CFBundleIdentifier</key><string>\(checkID)</string><key>CFBundleExecutable</key><string>check</string><key>CFBundlePackageType</key><string>APPL</string>"), in: root)
    try write("Applications/ViySystemCheck.app/Contents/PkgInfo", "APPL????", in: root)
    try write("Applications/ViySystemCheck.app/Contents/MacOS/check", "#!/bin/sh\n", in: root, run: true)
    for i in 1...300 { try write("Applications/ViySystemCheck.app/Contents/Resources/\(i % 10)/\(i).txt", "\(i)\n", in: root) }
    try write("Library/PrivilegedHelperTools/\(checkID).daemon", "#!/bin/sh\nexec /usr/bin/nc -lk 48123\n", in: root, run: true)
    try write("Library/LaunchDaemons/\(checkID).daemon.plist", String(format: plist, "<key>Label</key><string>\(checkID).daemon</string><key>ProgramArguments</key><array><string>/Library/PrivilegedHelperTools/\(checkID).daemon</string></array><key>RunAtLoad</key><true/>"), in: root)
    try write("postinstall", "#!/bin/sh\nset -e\necho '127.0.0.1 viycheck.test' >> /etc/hosts\ndscl . -create /Users/_viycheck\ndscl . -create /Users/_viycheck UniqueID 399\ndscl . -create /Users/_viycheck PrimaryGroupID 20\n"
              + "dscl . -create /Users/_viycheck UserShell /usr/bin/false\nlaunchctl bootstrap system /Library/LaunchDaemons/\(checkID).daemon.plist\n", in: scripts, run: true)
    let p = Process(), words = Pipe()
    p.executableURL = URL(filePath: "/usr/bin/pkgbuild")
    p.arguments = ["--root", root.path, "--scripts", scripts.path, "--identifier", checkID, "--version", "1.0", "--ownership", "recommended", "--install-location", "/", out.path]
    p.standardOutput = words; p.standardError = words
    try p.run()
    let said = String(decoding: words.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw Failure("pkgbuild: \(said)") }
    return out
}
