/// Tells the applications somebody works with from the many small ones that macOS runs for itself.
public enum UserApplication {
    private static let system = ["/System/", "/usr/", "/Library/Apple/", "/bin/", "/sbin/"]

    /// Whether macOS brought it, to run in the background or to open.
    public static func isOfMacOS(_ path: String) -> Bool { system.contains(where: path.hasPrefix) && !path.hasPrefix("/usr/local/") }

    /// An application without a Dock icon, by where its bundle lies: one of the menu bar counts, a part of macOS or a helper inside another application does not.
    public static func countsWithoutDock(_ path: String?) -> Bool {
        guard let path, path.hasSuffix(".app") || path.hasSuffix(".app/") else { return false }
        return !isOfMacOS(path) && !path.contains(".app/Contents/Frameworks/") && !path.contains(".framework/")
    }
}
