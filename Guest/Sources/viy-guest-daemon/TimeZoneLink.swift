import Foundation
import ViyGuestCore
import ViyProtocol
import notify

/// The time zone of the system: where `/etc/localtime` leads to.
enum TimeZoneLink {
    static func name() -> String? { (try? FileManager.default.destinationOfSymbolicLink(atPath: "/etc/localtime")).flatMap(ZoneNames.name(ofLink:)) }

    static func set(_ wanted: String) throws {
        let zone = try ZoneNames.find(wanted)
        // By the place of the VM macOS would change it again.
        _ = try? UserProcess.asRoot(["/usr/bin/defaults", "write", "/Library/Preferences/com.apple.timezone.auto", "Active", "-bool", "false"], timeout: 10)
        let r = try? UserProcess.asRoot(["/usr/sbin/systemsetup", "-settimezone", zone], timeout: 15)
        // It answers before the change is made. It refuses many names that macOS has a file for, such as UTC and Asia/Kolkata; so it is on 13.6 to 27.3.1.
        if r?.status == 0 { for _ in 0..<25 { if name() == zone { return tell() }; usleep(200_000) } }
        // The link is what the system reads. The new one is made beside it: into the folder of the zones not even root may write.
        let new = "/private/etc/localtime.viy"
        try? FileManager.default.removeItem(atPath: new)
        try FileManager.default.createSymbolicLink(atPath: new, withDestinationPath: ZoneNames.folder + "/" + zone)
        guard rename(new, "/private/etc/localtime") == 0 else {
            throw ViyError(.internalError, "systemsetup: \(r?.output ?? "") link: \(String(cString: strerror(errno))), now \(name() ?? "unknown")")
        }
        guard name() == zone else { throw ViyError(.internalError, "The time zone is \(name() ?? "unknown") after the change.") }
        tell()
    }

    /// Running programs keep the zone in memory until they hear this.
    private static func tell() { notify_post("com.apple.system.timezone") }
}
