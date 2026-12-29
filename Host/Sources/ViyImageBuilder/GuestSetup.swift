import Foundation
import ViyCore
import ViyProtocol

/// What is done in a new machine once it has a user and a desktop.
extension GuestDriver {
    /// Runs a command with sudo in the front Terminal. The password is typed only when its prompt is on the screen.
    /// `asksAgain` is the prompt of the command itself, which wants the same password.
    public func sudo(_ command: String, _ account: GuestAccount, asksAgain: String? = nil, done: String, _ seconds: Double) throws {
        self.account = account
        try input(.type("clear; sudo -k; sudo \(command)\n"))
        try wait("password prompt", 15) { t in t.contains { $0.text.contains("Password") } ? true : nil }
        try input(account.typed(.password), .key("return"))
        if let asksAgain {
            try wait("second prompt", 15) { t in t.contains { $0.text.localizedCaseInsensitiveContains(asksAgain) } ? true : nil }
            try input(account.typed(.password), .key("return"))
        }
        try wait(done, seconds) { t in t.contains { $0.text.contains(done) } ? true : nil }
    }

    /// The window that asks for the password at a start. macOS 13 shows the buttons Restart and Shut Down under it, 15 says
    /// that the password is required.
    static func loginWindow(_ t: [RecognizedText]) -> Bool {
        func has(_ words: String) -> Bool { t.contains { $0.text.contains(words) } }
        return has("Enter Password") && (has("Restart") || has("password is required"))
    }
    /// Whether it is still there, also while its field is full and says nothing.
    static func stillAtLoginWindow(_ t: [RecognizedText]) -> Bool {
        func has(_ words: String) -> Bool { t.contains { $0.text.contains(words) } }
        return has("Restart") && has("Shut Down") || has("password is required")
    }

    /// Setup Assistant leaves a machine that asks for the password at every start, until it is told otherwise.
    /// True when it did so.
    func logIn(_ account: GuestAccount) throws -> Bool {
        self.account = account
        let asks = try wait("desktop or login window", 180) { t -> Bool? in
            if menu(of: "Finder", in: t) != nil { return false }
            return Self.loginWindow(t) ? true : nil
        }
        guard asks else { return false }
        // The window shows before it listens, so the first letters may get lost. Three tries: more could lock the user out.
        for n in 1...3 {
            let field = try texts().first { $0.text.contains("Enter Password") }.map { ($0.frame.x + $0.frame.width / 2, $0.frame.y + $0.frame.height / 2) }
            if n == 1 { Thread.sleep(forTimeInterval: 2) }
            if let field { try input(.click(x: field.0, y: field.1)) }
            Thread.sleep(forTimeInterval: 0.5)
            try input(.key("cmd+a"), .key("delete"), account.typed(.password), .key("return"))
            log("logging in, try \(n)")
            for _ in 0..<15 {
                Thread.sleep(forTimeInterval: 1)
                if !Self.stillAtLoginWindow(try texts()) { return true }
            }
        }
        throw ViyError(.vmFailed, "macOS does not take the password of the account at the login window.", hint: "Look at the screen of the VM.")
    }

    /// From now on macOS logs in by itself and doesn't lock its screen. Works in the front Terminal.
    func stopAsking(_ account: GuestAccount) throws {
        // The marker is computed, so the typed command itself never matches. And the shell knows the user, so no journal has to.
        try sudo("sysadminctl -autologin set -userName \"$USER\" -password -; echo LOGIN$((41+1))", account, asksAgain: "password for", done: "LOGIN42", 40)
        try input(.type("clear; sysadminctl -screenLock off -password -; echo LOCK$((41+1))\n"))
        try wait("prompt of the screen lock", 15) { t in t.contains { $0.text.localizedCaseInsensitiveContains("password") && !$0.text.contains("sysadminctl") } ? true : nil }
        try input(account.typed(.password), .key("return"))
        try wait("LOCK42", 40) { t in t.contains { $0.text.contains("LOCK42") } ? true : nil }
    }

    /// From a desktop without guest tools to one that comes up with them by itself after every start. Ends shut down.
    /// Without `autoLogin` macOS is told to log in by itself only when it has asked for the password.
    /// Tells whether they have Accessibility already, for a machine that had guest tools before remembers that; nil when they did not say.
    @discardableResult
    func installTools(disk: URL, account: GuestAccount, autoLogin: Bool? = nil) throws -> Bool? {
        try start(disks: [disk]); let asked = try logIn(account); try waitDesktop(180); try open("Terminal")
        try sudo("'/Volumes/ViyVM Guest Tools/install.sh'", account, done: "ViyVM guest tools installed", 60)
        _ = try until("both parts connected", 30) { try status().guest.count == 2 ? true : nil }
        if autoLogin ?? asked {
            try stopAsking(account)
        }
        let settings: [String: String] = try client.call("vm.apply_settings", timeout: 100).result.decode()
        for (k, v) in settings.sorted(by: { $0.key < $1.key }) where v != "ok" { log("setting \(k): \(v)") }
        // Since macOS 14 a click on the wallpaper pushes all windows aside, with a tip about it the first time, so one click
        // that misses a window would take all of them away. macOS 26 also puts widgets on a new desktop, with the weather and
        // the city of this Mac.
        for (key, on) in [("EnableStandardClickToShowDesktop", "false"), ("HasDisplayedShowDesktopEducation", "true"), ("StandardHideWidgets", "true"), ("StageManagerHideWidgets", "true")] {
            let r = try exec("/usr/bin/defaults", "write", "com.apple.WindowManager", key, "-bool", on)
            if r.status != 0 { log("setting \(key): \(r.errors)") }
        }
        try stopAnalytics()
        try closeBackgroundAlert()
        // The history of a machine that somebody has worked in is theirs.
        if isOurs { try input(.type("clear; rm -f ~/.zsh_history\n"), .wait(ms: 500)) }
        try input(.key("cmd+q"), .wait(ms: 1500))
        // Closes the Finder window that was used to open Terminal.
        try input(.key("cmd+option+w"), .wait(ms: 800))
        try noWindows()
        try stop()
        // Without the disk, everything has to come up by itself.
        try start(waitForGuest: true)
        _ = try until("both parts after a restart", 20) { try status().guest.count == 2 ? true : nil }
        try waitDesktop()
        try closeBackgroundAlert()
        try waitForRest()
        try noWindows()
        // Right after a start the answer may be missing.
        let has = try answer(within: 15) { try status().accessibility }
        try stop()
        return has
    }

    /// What was told in this time; nil when nothing was.
    func answer<T>(within seconds: Double, _ ask: () throws -> T?) throws -> T? {
        let end = Date().addingTimeInterval(seconds)
        repeat { if let a = try ask() { return a }; usleep(250_000) } while Date() < end
        return nil
    }

    /// What the box on the screen "Analytics" of the first start should have done. Nobody sees there whether it did.
    public func stopAnalytics() throws {
        let file = "/Library/Application Support/CrashReporter/DiagnosticMessagesHistory.plist"
        for key in ["AutoSubmit", "ThirdPartyDataSubmit"] where try exec("/usr/bin/defaults", "read", file, key).output.hasPrefix("1") {
            _ = try exec("/usr/bin/defaults", "write", file, key, "-bool", "false")
            let now = try exec("/usr/bin/defaults", "read", file, key).output
            log("\(key) was still on, now \(now.hasPrefix("0") ? "off" : "\"\(now)\"")")
        }
    }

    /// What macOS does once, after the first login: Spotlight reads the disk, and macOS 27 goes through all applications for Siri and Shortcuts, which
    /// kept most of the processors of 27.3.1 busy for four minutes. Shut down before it is over, every clone would do it again.
    public func waitForRest(_ seconds: Double = 900) throws {
        let began = Date(), spotlight = "ps -Axo %cpu=,comm= | awk '/mds_stores|mdworker|mds$|spotlightknowledged/ {s += $1} END {print s + 0}'"
        func passed() -> Int { Int(Date().timeIntervalSince(began)) }
        var calm = 0
        log("waiting until macOS has done its own work")
        while Date().timeIntervalSince(began) < seconds {
            let out = try exec("/bin/sh", "-c", "\(spotlight); \(Calm.look.joined(separator: " "))").output
            calm = Calm.isAtRest(spotlightAndTop: out) ? calm + 1 : 0
            if calm == 4 { return log("macOS is at rest after \(passed()) s") }
            sleep(4)
        }
        log("macOS still works after \(passed()) s; clones may do some of it again")
    }

    /// Turns the Accessibility permission of ViyGuestTools.app on in System Settings. Ends shut down.
    func grantAccessibility(_ account: GuestAccount) throws {
        self.account = account
        try start(waitForGuest: true); try waitDesktop()
        func check(_ expected: Bool) throws {
            _ = try until("accessibility \(expected)", 15) { try status().accessibility == expected ? true : nil }
            // What the daemon starts must not share the permission of the app.
            let own = try until("the daemon answers", 10) { try? exec("/usr/local/libexec/viy-guest-daemon", "--ax-status") }
            guard own.output.contains("accessibility false") else { throw failed("a command of the daemon has Accessibility: \(own)") }
        }
        try check(false)
        try client.call("vm.request_accessibility")
        if let os = try status().guest["session"]?.os, let major = Int(os.prefix { $0 != "." }), major >= 27 { try overrideProtections(account) } else { try turnOnAccessibility(account) }
        try check(true)
        try input(.key("cmd+q"), .wait(ms: 1000))
        try noWindows()
        try stop(); try start(waitForGuest: true); try waitDesktop()
        try check(true)
        try noWindows(after: 8)
        try stop()
    }
}
