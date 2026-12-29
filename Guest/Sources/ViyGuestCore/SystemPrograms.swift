import ViyProtocol

/// Programs of macOS whose windows get the password of the user. Any program can take their name or bundle identifier for itself, but none can
/// lie on the sealed part of the system.
public enum SystemPrograms {
    static let ids = ["com.apple.loginwindow", "com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent", "com.apple.systempreferences", "com.apple.UserNotificationCenter"]
    private static let words = Set(ids.map { $0.lowercased() } + ids.compactMap { $0.split(separator: ".").last?.lowercased() })

    /// `/System/Volumes` leads to the part that users can write.
    static func isSealed(_ path: String) -> Bool { path.hasPrefix("/System/") && !path.hasPrefix("/System/Volumes/") }

    /// The window server has windows under its own name, which nobody means.
    public static func isWindowServer(_ pid: Int32, name: String) -> Bool { name == "Window Server" && isSealed(SecureInput.path(pid)) }
}

extension AppInfo {
    /// As a process calls itself, except that nobody is taken for one of `SystemPrograms` who is none.
    public static func seen(pid: Int32, name: String, bundleID: String?, path: (Int32) -> String = SecureInput.path) -> AppInfo {
        guard SystemPrograms.claims(name) || bundleID.map(SystemPrograms.claims) == true, !SystemPrograms.isSealed(path(pid)) else { return AppInfo(pid: pid, name: name, bundleID: bundleID) }
        return AppInfo(pid: pid, name: name + " (not of macOS)", bundleID: nil)
    }
}

extension SystemPrograms {
    fileprivate static func claims(_ word: String) -> Bool { words.contains(word.lowercased()) }
}
