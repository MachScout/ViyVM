import Foundation
import IOKit

/// The user at the screen, readable by any process.
public struct ConsoleSession: Equatable, Sendable {
    public var user: String
    public var uid: UInt32
    public var locked: Bool
    /// Process that holds secure keyboard entry, which password fields turn on.
    public var secureInputPID: Int32?

    public static func current() -> ConsoleSession? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, nil, 0)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        return parse(users)
    }

    static func parse(_ users: [[String: Any]]) -> ConsoleSession? {
        for u in users where u["kCGSSessionOnConsoleKey"] as? Bool == true {
            guard let name = u["kCGSSessionUserNameKey"] as? String, let uid = (u["kCGSSessionUserIDKey"] as? NSNumber)?.uint32Value,
                  u["kCGSessionLoginDoneKey"] as? Bool == true, uid >= 500 else { return nil }
            return ConsoleSession(user: name, uid: uid, locked: u["CGSSessionScreenIsLocked"] as? Bool ?? false,
                                  secureInputPID: (u["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value)
        }
        return nil
    }

    /// Why nobody sees now what a process of the user `uid` draws; nil when it can be seen.
    public static func unseen(_ now: ConsoleSession?, uid: UInt32, displayOff: Bool) -> String? {
        if displayOff { return "the display is off" }
        guard let now, now.uid == uid else { return "another user is at the screen" }
        return now.locked ? "the screen is locked" : nil
    }
}

extension ProcessInfo {
    /// "13.6" and "22G120".
    public var systemVersion: (version: String, build: String) {
        let v = operatingSystemVersion
        var build = [UInt8](repeating: 0, count: 32), size = build.count
        sysctlbyname("kern.osversion", &build, &size, nil, 0)
        return ("\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : ""), String(decoding: build.prefix { $0 != 0 }, as: UTF8.self))
    }
}
