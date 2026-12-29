import AppKit
import ViyGuestCore
import ViyProtocol

enum Windows {
    /// Places and order come from the window server each time: that takes a fraction of a millisecond and is never late.
    /// Titles and the rest that applications have to be asked for are remembered.
    static func list(_ r: WindowsRequest = .init()) -> WindowList {
        var windows = map()
        let front = AXWindows.activeApp(windows), trusted = AXIsProcessTrusted()
        if r.all == true { windows += offScreen(besides: Set(windows.map(\.id)), trusted: trusted) }
        return WindowList(windows: trusted ? AXWindows.enrich(windows, activePID: front?.processIdentifier) : windows, activeApp: front.map(AppInfo.init), accessibility: trusted,
                          apps: NSWorkspace.shared.runningApplications.filter { counts($0) && $0.isFinishedLaunching && !$0.isTerminated }.map(AppInfo.init))
    }

    /// Has a Dock icon, or lives in the menu bar and is no part of macOS.
    private static func counts(_ a: NSRunningApplication) -> Bool {
        a.activationPolicy == .regular || a.activationPolicy == .accessory && UserApplication.countsWithoutDock(a.bundleURL?.path)
    }

    /// The windows on the screen with what can be seen of them.
    static func map() -> [WindowInfo] {
        let raw = read(.optionOnScreenOnly), b = CGDisplayBounds(CGMainDisplayID())
        return ScreenMap.fill(raw.compactMap(parse), on: Rect(x: b.minX, y: b.minY, width: b.width, height: b.height),
                              clear: Set(raw.filter { ($0[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 < 1 }.compactMap { parse($0)?.id }))
    }

    /// Front to back. Titles need a permission and are added from Accessibility.
    static func onScreen() -> [WindowInfo] {
        read(.optionOnScreenOnly).compactMap(parse)
    }

    /// Also of windows that `parse` leaves out: one that is clear or a point wide can have the keyboard.
    static func hasAny(_ pid: Int32) -> Bool { read(.optionOnScreenOnly).contains { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid } }

    private static func read(_ option: CGWindowListOption) -> [[String: Any]] {
        CGWindowListCopyWindowInfo([option, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    /// Minimized, hidden, or in another space. Applications keep many helpers there, such as a menu bar for each space;
    /// Accessibility tells the real ones, and without it only the size does.
    private static func offScreen(besides known: Set<String>, trusted: Bool) -> [WindowInfo] {
        let counted = Set(NSWorkspace.shared.runningApplications.filter(counts).map(\.processIdentifier))
        let others = read(.optionAll).compactMap(parse).filter { !known.contains($0.id) && $0.layer == 0 && counted.contains($0.app.pid) && $0.frame.height > 50 }
        let real = trusted ? Set(Set(others.map(\.app.pid)).flatMap { AXWindows.of($0, listed: others).compactMap(\.id) }) : nil
        return others.filter { real?.contains($0.id) ?? true }.map { var w = $0; w.onScreen = false; w.share = 0; return w }
    }

    static func parse(_ w: [String: Any]) -> WindowInfo? {
        guard let number = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value, let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let bounds = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: bounds) else { return nil }
        let owner = w[kCGWindowOwnerName as String] as? String ?? "?"
        // The window server's own windows are the menu bar's back and the pointer; empty or clear ones are helpers.
        guard !SystemPrograms.isWindowServer(pid, name: owner), r.width > 1, r.height > 1, (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0 else { return nil }
        return WindowInfo(id: "w\(number)", app: .seen(pid: pid, name: owner, bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier),
                          frame: Rect(x: r.minX, y: r.minY, width: r.width, height: r.height), layer: (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0)
    }

    /// Whether a window lives, also when it is not on the screen.
    static func exists(_ id: String) -> WindowTracker.Existence {
        guard let number = UInt32(id.dropFirst()) else { return .unknown }
        if let known = SkyLight.shared.windowExists(number) { return known ? .yes : .no }
        guard let all = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]], !all.isEmpty else { return .unknown }
        return all.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == number } ? .yes : .no
    }
}

extension AppInfo {
    init(_ a: NSRunningApplication) { self = .seen(pid: a.processIdentifier, name: a.localizedName ?? "?", bundleID: a.bundleIdentifier) }
}
