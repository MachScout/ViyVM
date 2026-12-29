import Foundation
import ViyCore
import ViyProtocol

extension GuestDriver {
    /// macOS 13: the system's dialog leads to the list, where ViyGuestTools gets switched on.
    func turnOnAccessibility(_ account: GuestAccount) throws {
        let open = try wait("permission dialog", 15) { t in t.first { $0.text == "Open System Settings" } }
        try input(.click(x: open.center.x, y: open.center.y))
        func listed(_ t: [RecognizedText]) -> RecognizedText? { t.contains { $0.text.contains("control your computer") } ? t.first { $0.text == "ViyGuestTools" } : nil }
        let row: RecognizedText
        do { row = try wait("ViyGuestTools in the list", 15, listed) } catch {
            // Starting for the first time, System Settings may stop one level above the list.
            log("going on to the list")
            var section: RecognizedText?
            for _ in 0..<6 where section == nil {
                section = try texts().first { $0.text == "Accessibility" && $0.frame.x > 520 }
                if section == nil { try input(.scroll(x: 750, y: 500, direction: .down, amount: 3), .wait(ms: 700)) }
            }
            guard let section else { throw error }
            try input(.click(x: section.center.x, y: section.center.y), .wait(ms: 800))
            row = try wait("ViyGuestTools in the list", 20, listed)
        }
        guard let settings = try status().windows?.first(where: { $0.app.bundleID == "com.apple.systempreferences" && $0.layer == 0 }) else { throw failed("no settings window") }
        try input(.wait(ms: 500), .click(x: settings.frame.x + settings.frame.width - 43, y: row.center.y))
        try wait("password prompt", 10) { t in t.contains { $0.text.contains("Modify Settings") } && t.contains { $0.text == "Password" } ? true : nil }
        try input(.type(account.password.reveal()), .key("return"), .wait(ms: 1500))
    }

    /// macOS 27: there is no dialog. ViyGuestTools is added from the applications that asked lately, with control of the whole
    /// system. That turns off the protection of all data in the VM from ViyGuestTools, so it is only for test machines.
    func overrideProtections(_ account: GuestAccount) throws {
        guard try exec("/usr/bin/open", "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility").status == 0 else { throw failed("System Settings did not open") }
        func click(_ t: RecognizedText) throws { try input(.click(x: t.center.x, y: t.center.y), .wait(ms: 1200)) }
        try wait("the section", 30) { t in t.contains { $0.text.contains("override system and app protections will appear") } ? true : nil }
        // The settled window: + is at the left of the bar under the empty list.
        sleep(1)
        let empty = try wait("empty list", 5) { t in t.first { $0.text.contains("override system and app protections will appear") } }
        guard let w = try status().windows?.first(where: { $0.app.bundleID == "com.apple.systempreferences" && $0.layer == 0 }) else { throw failed("no settings window") }
        try input(.click(x: w.frame.x + 264, y: empty.center.y + 35))
        try click(wait("ViyGuestTools in the menu", 15) { t in
            t.contains { $0.text.contains("Recently Requested") } ? t.first { $0.text.hasSuffix("ViyGuestTools") } : nil
        })
        try click(wait("choice of the level", 15) { t in t.first { $0.text == "Override System Protections" } })
        try wait("list of what it allows", 15) { t in t.contains { $0.text.contains("review what this app will be able to do") } ? true : nil }

        // Each item is confirmed on its own. These five were read and agreed to; a sixth would be something new.
        var confirmed = 0, idle = 0, passes = 1
        while idle < 3 || confirmed < 5 && passes < 3 {
            // A button may have been missed in the middle of a scroll: once more from the top. Confirmed items show Undo instead.
            if idle >= 3 { passes += 1; idle = 0; try input(.scroll(x: 640, y: 590, direction: .up, amount: 40), .wait(ms: 1200)) }
            // The red OK is easily missed on the whole screen; the column of the buttons gives all of them.
            let t = try texts(in: Rect(x: 700, y: 320, width: 200, height: 330)) + texts()
            if let ok = t.first(where: { $0.text == "OK" && $0.frame.x > 800 && $0.center.y < 640 }) {
                guard confirmed < 5 else { throw failed("macOS asks for more than the five known items") }
                try click(ok); confirmed += 1; idle = 0
            } else { try input(.scroll(x: 640, y: 590, direction: .down, amount: 4), .wait(ms: 1000)); idle += 1 }
        }
        guard confirmed == 5 else { throw failed("confirmed \(confirmed) items instead of 5") }
        log("confirmed 5 items")
        try click(wait("the button", 5) { t in t.first { $0.text.hasPrefix("Allow System") } })
        try wait("password prompt", 15) { t in t.contains { $0.text.contains("Modify Settings") } && t.contains { $0.text.contains("Password") } ? true : nil }
        try input(.type(account.password.reveal()), .key("return"), .wait(ms: 1500))
    }
}
