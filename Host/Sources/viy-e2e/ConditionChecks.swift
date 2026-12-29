import CoreGraphics
import Foundation
import ViyCore
import ViyImageBuilder
import ViyProtocol

/// Sets every condition, looks at macOS itself whether it is so, and takes all back: in a running system, after a saved state,
/// after a restart and after the VM was switched off hard. Takes about five minutes.
/// The look differs between the versions of macOS: what one of them does not take is collected and told at the end, so that one run tells everything.
func conditionChecks(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("conditions", image))) { vm in
        try vm.start(waitForGuest: true); try vm.closeBackgroundAlert()
        try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
        try vm.bothParts()
        let before = try vm.conditions(), boot = try vm.bootID()
        vm.log("macOS \(try vm.status().guest["root"]?.os ?? "?") before:\n    " + before.lines.joined(separator: "\n    "))
        guard before.changed.isEmpty, before.ahead == nil, before.heldSpace == nil else { throw Failure("the image has conditions of its own") }

        var wrong: [String] = []
        try vm.look(&wrong)
        try vm.zoneAndClock()
        try vm.space()

        // The clock goes on ahead of the right time after a pause that macOS there knows nothing of.
        try vm.set(ConditionChange(time: "+30d"))
        if MacScreen.isLocked { vm.log("NOTE: this Mac is locked, and then nothing goes on from a saved state. That part is left out.") } else {
            try home.stop(vm.name, save: true)
            sleep(6)
            try vm.start(waitForGuest: true); try vm.bothParts()
            try vm.clock(ahead: 30 * 86_400, "after a saved state")
            guard try vm.bootID() == boot else { throw Failure("the guest booted instead of going on") }
        }
        // The signature of the tools is checked under a wrong clock too.
        try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
        try vm.bothParts()
        try vm.clock(ahead: 30 * 86_400, "after an update of the guest tools")

        // For Finder and the menu bar.
        let r = try vm.set(ConditionChange(language: "de", region: "DE", restart: true))
        guard r.restarted == true, r.state.restartPending != true, try vm.bootID() != boot else { throw Failure("not restarted: \(r)") }
        try vm.clock(ahead: 30 * 86_400, "after a restart")
        _ = try vm.until("the menu bar of Finder in German", 30) {
            let bar: ElementList? = try? vm.client.call("vm.elements", ElementsRequest(scope: .menuBar, seconds: 5), timeout: 30).result.decode()
            return bar?.all.contains { $0.name == "Ablage" } == true ? true : nil
        }
        let again = Date(), same = try vm.set(ConditionChange(language: "de", region: "DE", restart: true))
        guard same.restarted != true, Date().timeIntervalSince(again) < 20 else { throw Failure("restarted without a reason") }

        // Switched off hard with the space held: it is still known whose it is.
        try vm.set(ConditionChange(freeSpace: ByteSize(700_000_000)))
        try home.stop(vm.name, force: true)
        try vm.start(waitForGuest: true); try vm.bothParts()
        try vm.clock(ahead: 30 * 86_400, "after it was switched off hard")
        guard let held = try vm.conditions().heldSpace, held.bytes > 0 else { throw Failure("the space is not held any more") }

        let last = try vm.set(ConditionChange(reset: true, restart: true)), after = last.state
        guard last.restarted == true, after.changed.isEmpty, after.ahead == nil, after.heldSpace == nil else { throw Failure("not everything went back: \(after)") }
        guard after.language == before.language, after.region == before.region, after.timeZone == before.timeZone, after.networkTime == before.networkTime, after.appearance == before.appearance, after.accent == before.accent,
              after.moreContrast == before.moreContrast, after.lessMotion == before.lessMotion, after.lessTransparency == before.lessTransparency, after.textSize == before.textSize else { throw Failure("not as before: \(after)") }
        guard let a = after.freeSpace?.bytes, let b = before.freeSpace?.bytes, a > b - 2_000_000_000 else { throw Failure("the space did not come back: \(after)") }
        try vm.clock(ahead: 0, "after a reset")
        vm.log("after:\n    " + after.lines.joined(separator: "\n    "))
        guard try vm.set(ConditionChange(reset: true)).steps.isEmpty else { throw Failure("a second reset had something to do") }
        try vm.stop()
        guard wrong.isEmpty else { throw Failure("the rest works, but this macOS did not do:\n    " + wrong.joined(separator: "\n    ")) }
    }
}

extension LiveVM {
    fileprivate func bothParts() throws { _ = try until("both parts", 60) { let s = try status(); return s.state == .guestReady && s.windows != nil && s.guest["root"]?.capabilities.contains(.conditions) == true ? true : nil } }
    fileprivate func conditions() throws -> ConditionState { (try client.call("vm.conditions", timeout: 60).result.decode() as ConditionResult).state }
    fileprivate func bootID() throws -> String { try sh("sysctl -n kern.bootsessionuuid").output }

    /// Everything has to work, unless the caller looks at what does not.
    @discardableResult fileprivate func set(_ c: ConditionChange, strict: Bool = true) throws -> ConditionResult {
        let r: ConditionResult = try client.call("vm.conditions_set", c, timeout: c.patience).result.decode()
        log("\(c.summary)\n    " + r.lines.joined(separator: "\n    "))
        if strict, !r.failed.isEmpty { throw Failure(r.failed.map(\.line).joined(separator: "; ")) }
        return r
    }

    fileprivate func clock(ahead: Double, _ when: String) throws {
        // The connection may be there a moment before the clock is told.
        _ = try until("the clock \(when)", 10) { () -> Bool? in
            guard let there = Double(try sh("date +%s").output.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            return abs(there - Date().timeIntervalSince1970 - ahead) < 3 ? true : nil
        }
    }

    // MARK: The look

    /// Of the middle of the screen, 0 to 255.
    private func brightness() throws -> Double {
        let image = try screenshot(), c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        let w = Double(image.width), h = Double(image.height)
        guard let part = image.cropping(to: CGRect(x: w * 0.35, y: h * 0.35, width: w * 0.3, height: h * 0.3)) else { throw Failure("no picture") }
        c.interpolationQuality = .high
        c.draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(c.data!.load(as: UInt8.self))
    }

    fileprivate func look(_ wrong: inout [String]) throws {
        // An application that runs already, over the whole screen.
        guard try sh("open -a TextEdit --args -NSShowAppCentricOpenPanelInsteadOfUntitledFile NO -ApplePersistenceIgnoreState YES").status == 0 else { throw Failure("TextEdit did not open") }
        _ = try until("a window of TextEdit", 30) { try status().windows?.contains { $0.app.name == "TextEdit" } == true ? true : nil }
        try input(.key("ctrl+cmd+f"), .wait(ms: 2500))
        let light = try brightness()

        let all = ConditionChange(appearance: .dark, accent: .pink, textCorrections: false, moreContrast: true, lessMotion: true, lessTransparency: true, textSize: .large)
        let r = try set(all, strict: false), old = try sh("sw_vers -productVersion").output.hasPrefix("13.")
        // It has to be told on macOS 13, and is all right there.
        let missing = "text size: FAILED, macOS 13 has no such setting", failed = r.failed.map(\.line)
        if old, !failed.contains(missing) { wrong.append("macOS 13 is told to have a text size") }
        wrong += old ? failed.filter { $0 != missing } : failed
        // System Settings was in front of it for some of them.
        _ = try sh("open -a TextEdit"); usleep(2_500_000)
        let dark = try brightness()
        log(String(format: "brightness of a running application: %.0f, then %.0f", light, dark))
        if light - dark < 100 { wrong.append("TextEdit that ran did not become dark") }
        func done(_ n: ConditionName) -> Bool { r.steps.contains { $0.name == n && $0.outcome == .set } }

        // As a new application would read it, not as the guest tools tell it.
        func reads(_ n: ConditionName, _ command: String, _ value: String) throws {
            guard done(n) else { return }
            let told = try sh(command).output.trimmingCharacters(in: .whitespacesAndNewlines)
            if told != value { wrong.append("\(n.words): \(command) tells \"\(told)\", not \"\(value)\"") }
        }
        try reads(.appearance, "defaults read -g AppleInterfaceStyle", "Dark")
        try reads(.accent, "defaults read -g AppleAccentColor", "6")
        try reads(.textCorrections, "defaults read -g NSAutomaticCapitalizationEnabled", "0")
        try reads(.moreContrast, "defaults read com.apple.universalaccess increaseContrast", "1")
        try reads(.lessMotion, "defaults read com.apple.universalaccess reduceMotion", "1")
        try reads(.lessTransparency, "defaults read com.apple.universalaccess reduceTransparency", "1")

        // Language alone, without a restart: an application that starts now has it.
        let l = try set(ConditionChange(language: "de", region: "DE"))
        guard l.state.restartPending == true, l.restarted != true else { throw Failure("Finder keeps the old language, and nobody said so") }
        guard try sh("defaults read -g AppleLocale").output.hasPrefix("de_DE") else { throw Failure("the locale is not de_DE") }
        try input(.key("ctrl+cmd+f"), .wait(ms: 2000)); _ = try sh("killall TextEdit; sleep 1; open -a TextEdit")
        _ = try until("the menu bar of a new TextEdit in German", 30) {
            let bar: ElementList? = try? client.call("vm.elements", ElementsRequest(scope: .menuBar, seconds: 5), timeout: 30).result.decode()
            return bar?.all.contains { $0.name == "Ablage" } == true ? true : nil
        }
        _ = try sh("killall TextEdit")

        let back = try set(ConditionChange(reset: true)), left = back.state.changed
        guard left.isEmpty, back.state.restartPending != true else { throw Failure("not taken back: \(left)") }
        // The contrast alone: macOS switches the transparency with it, and does not switch that one back.
        if done(.moreContrast), done(.lessTransparency) {
            try set(ConditionChange(moreContrast: true))
            let after = try set(ConditionChange(reset: true)).state
            guard after.changed.isEmpty, after.moreContrast == back.state.moreContrast, after.lessTransparency == back.state.lessTransparency else { throw Failure("the contrast has left something behind: \(after)") }
        }
        usleep(1_500_000)
    }

    // MARK: Time

    /// Over the change to summer time, in a zone with one.
    fileprivate func zoneAndClock() throws {
        // The first one macOS sets by its own program, which refuses the others.
        for (zone, offset) in [("America/New_York", "-0"), ("Asia/Kolkata", "+0530"), ("UTC", "+0000")] {
            let r = try set(ConditionChange(timeZone: zone)), told = try sh("date +%z").output
            guard r.state.timeZone == zone, told.hasPrefix(offset) else { throw Failure("\(zone): \(r.state.timeZone ?? "?"), \(told)") }
        }
        try set(ConditionChange(timeZone: "Europe/Kyiv", time: "2027-03-28 02:59:50"))
        let first = try sh("date '+%F %H:%M %Z'").output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard first == "2027-03-28 02:59 EET" else { throw Failure("the clock tells \(first)") }
        _ = try until("summer time", 20) { try sh("date '+%F %H:%M %Z'").output.hasPrefix("2027-03-28 04:00 EEST") ? true : nil }
        // Nobody puts it right behind our back: macOS would do it within a minute.
        sleep(60)
        guard try sh("date +%F").output.hasPrefix("2027-03-28") else { throw Failure("macOS put the clock right again") }
        // The same moment once more, as between two tests.
        try set(ConditionChange(time: "2027-03-28 02:59:50"))
        guard try sh("date +%H").output.hasPrefix("02") else { throw Failure("the time did not begin anew") }
        let missing = try set(ConditionChange(time: "2027-03-28 03:30:00"), strict: false)
        guard missing.failed.first?.problem?.contains("does not exist") == true, try sh("date +%H").output.hasPrefix("02") else { throw Failure("an hour that does not exist was taken") }
        let back = try set(ConditionChange(reset: true))
        guard back.state.networkTime == true, back.state.changed.isEmpty else { throw Failure("time did not go back: \(back.state)") }
        try clock(ahead: 0, "after a reset")
    }

    // MARK: Space

    /// The file of the disk takes no more place on this Mac, though the disk in the VM is nearly full.
    fileprivate func space() throws {
        func onTheMac() throws -> Int { try home.open(.vms, name).disk.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize ?? 0 }
        _ = try sh("sync")
        let had = try onTheMac()
        // The first time the disk of a new VM is nearly full, macOS deletes what it can do without, up to 6 seconds after the command:
        // 390 MB on 27.3.1, 60 MB on 26.6.2. Then the same is asked for again, as the guide says.
        func leave(_ wanted: Int64) throws {
            for n in 1...3 {
                let r = try set(ConditionChange(freeSpace: ByteSize(wanted)))
                let df = try sh("df -k /System/Volumes/Data | tail -1 | awk '{print $4}'").output.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let free = r.state.freeSpace?.bytes, let kb = Int64(df) else { throw Failure("free: \(r.state.freeSpace?.text ?? "?"), df: \(df)") }
                log("free \(free / 1_000_000) MB, df tells \(df) KB, the file of the disk grew by \((try onTheMac() - had) / 1_000_000) MB")
                if abs(free - wanted) < 60_000_000, abs(kb * 1024 - wanted) < 150_000_000 { return }
                guard n < 3, max(free, kb * 1024) > wanted else { throw Failure("free: \(free) instead of \(wanted), df: \(df) KB") }
            }
        }
        for wanted: Int64 in [2_000_000_000, 500_000_000, 1_000_000_000] { try leave(wanted) }
        // An application sees a full disk.
        let full = try sh("dd if=/dev/zero of=$HOME/big bs=1m count=1500 2>&1; rm -f $HOME/big", timeout: 120)
        guard full.output.contains("No space left") else { throw Failure("1.5 GB found a place in 1 GB: \(full.output)") }
        _ = try sh("sync")
        // What the application wrote itself is in the file, and what macOS wrote meanwhile.
        guard try onTheMac() - had < 2_500_000_000 else { throw Failure("the file of the disk grew by \((try onTheMac() - had) / 1_000_000) MB") }
        try bothParts()
        let r = try set(ConditionChange(reset: true))
        guard r.state.heldSpace == nil, r.state.changed.isEmpty else { throw Failure("space is still held") }
    }
}
