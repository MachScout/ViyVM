import ViyProtocol

extension WindowInfo {
    /// Parts of macOS with many small windows above the others, such as every item of the menu bar. They have no titles worth asking for.
    private static let untitled: Set<String> = ["com.apple.dock", "com.apple.controlcenter", "com.apple.systemuiserver", "com.apple.notificationcenterui", "com.apple.WindowManager",
                                                "com.apple.TextInputMenuAgent", "com.apple.Spotlight", "com.apple.wallpaper.agent"]

    /// Its application is asked for its title: ordinary windows, and modal panels and alerts, which lie higher.
    /// Icons in the menu bar are left out: asking every application that has one made each list slow.
    public var mayHaveTitle: Bool { layer == 0 || isFloating && !(app.bundleID.map(Self.untitled.contains) ?? false) }
}
