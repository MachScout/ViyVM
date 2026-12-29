import Foundation
import ViyGuestCore
import ViyProtocol

/// Settings that keep a test machine calm. Each reports "ok" or what went wrong; one failure does not stop the others.
enum Settings {
    /// Right before macOS ends or restarts.
    static func beforeTheEnd() {
        // loginwindow keeps a list of the open applications up to date and opens them at the next login, whatever its settings say. Emptied now, it
        // leaves the next login with an empty desktop.
        _ = try? UserProcess.run(["/bin/sh", "-c",
            "defaults -currentHost delete com.apple.loginwindow TALAppsToRelaunchAtLogin; rm -rf \"$HOME/Library/Saved Application State\"/*.savedState"], timeout: 5)
        if !Conditions.desk.settle() { log("before the end: it is not sure that all settings are on the disk") }
    }

    /// cfprefsd says that a setting is written, and writes it up to ten seconds later. A shutdown does not wait for that, and what was changed last
    /// was lost, seen on 27.3.1. When it is asked to end, it writes everything first. It has a process for each user. False when one is still there.
    static func settle() -> Bool {
        let r = try? UserProcess.asRoot(["/bin/sh", "-c", "p=$(/usr/bin/pgrep -x cfprefsd) && kill $p; for i in $(/usr/bin/seq 80); do kill -0 $p 2>/dev/null || exit 0; sleep 0.1; done; exit 1"], timeout: 12)
        return r?.status == 0
    }

    static func apply() -> [String: String] {
        var out: [String: String] = [:]
        func root(_ name: String, _ command: [String]) {
            do {
                let r = try UserProcess.asRoot(command, timeout: 15)
                out[name] = r.status == 0 ? "ok" : "exit \(r.status): \((r.errors + r.output).prefix(200))"
            } catch { out[name] = "\(error)" }
        }
        func user(_ name: String, _ command: [String]) {
            do {
                let r = try UserProcess.run(command, timeout: 15)
                out[name] = r.status == 0 ? "ok" : "exit \(r.status): \((r.errors + r.output).prefix(200))"
            } catch { out[name] = "\(error)" }
        }
        root("sleep", ["/usr/bin/pmset", "-a", "sleep", "0", "displaysleep", "0", "disksleep", "0"])
        user("screensaver", ["/usr/bin/defaults", "-currentHost", "write", "com.apple.screensaver", "idleTime", "-int", "0"])
        // Settings of "this machine" are lost in clones with another ECID; this one stays.
        user("screensaverAnyMachine", ["/usr/bin/defaults", "write", "com.apple.screensaver", "idleTime", "-int", "0"])
        user("scrolling", ["/usr/bin/defaults", "write", "-g", "com.apple.swipescrolldirection", "-bool", "false"])
        // macOS 27 keeps saved windows where nobody else can delete them; this stops applications from saving any.
        user("savedWindows", ["/usr/bin/defaults", "write", "-g", "ApplePersistence", "-bool", "false"])
        user("windowRestore", ["/usr/bin/defaults", "write", "-g", "NSQuitAlwaysKeepsWindows", "-bool", "false"])
        user("saveAtLogout", ["/usr/bin/defaults", "write", "com.apple.loginwindow", "TALLogoutSavesState", "-bool", "false"])
        // To compare the screen with a film or a log. The program that draws the clock reads this only when it starts.
        user("clockSeconds", ["/bin/sh", "-c", "[ \"$(defaults read com.apple.menuextra.clock ShowSeconds 2>/dev/null)\" = 1 ] || { defaults write com.apple.menuextra.clock ShowSeconds -bool true && { killall ControlCenter 2>/dev/null; true; }; }"])
        out["timeZone"] = timeZone()
        return out
    }

    private static func timeZone() -> String {
        _ = try? UserProcess.asRoot(["/usr/bin/defaults", "write", "/Library/Preferences/com.apple.timezone.auto", "Active", "-bool", "false"], timeout: 10)
        if let now = TimeZoneLink.name(), ["UTC", "GMT"].contains(now.components(separatedBy: "/").last!) { return "ok" }
        do { try TimeZoneLink.set("GMT"); return "ok" } catch { return (error as? ViyError)?.message ?? "\(error)" }
    }
}
