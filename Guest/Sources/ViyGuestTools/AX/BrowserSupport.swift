import AppKit
import ViyGuestCore
import ViyProtocol

/// Browsers built on Chromium build their element tree only when asked to.
enum BrowserSupport {
    private static let asked = OncePerProcess()

    private static let chromium = ["com.google.Chrome", "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi",
                                   "com.operasoftware.Opera", "company.thebrowser.Browser"]

    static func forget(_ pid: Int32) { asked.forget(pid) }

    /// The attribute that turns the tree on; nil for other applications.
    static func attribute(_ app: NSRunningApplication) -> String? {
        if let id = app.bundleIdentifier, chromium.contains(where: { id == $0 || id.hasPrefix($0 + ".") }) { return "AXEnhancedUserInterface" }
        guard let url = app.bundleURL else { return nil }
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path) ? "AXManualAccessibility" : nil
    }

    /// Asks once per process and waits until a page shows up in the tree, at most `seconds`.
    static func prepare(_ app: NSRunningApplication, seconds: Double) {
        guard let name = attribute(app) else { return }
        let element = Element(pid: app.processIdentifier), end = ProcessInfo.processInfo.systemUptime + min(5, seconds)
        // A browser that is still starting does not take it; then the next try or the next read does it.
        while true {
            let worked = asked.run(app.processIdentifier) {
                let r = AXUIElementSetAttributeValue(element.raw, name as CFString, kCFBooleanTrue)
                log("\(app.localizedName ?? "?"): \(name) \(r.rawValue)")
                // Some versions do as asked and still answer "not implemented"; only silence means that it did not arrive.
                return r != .cannotComplete
            }
            guard let worked else { return }
            if worked { break }
            guard ProcessInfo.processInfo.systemUptime < end else { return }
            Thread.sleep(forTimeInterval: 0.3)
        }
        var size = -1
        while ProcessInfo.processInfo.systemUptime < end {
            Thread.sleep(forTimeInterval: 0.3)
            guard let window = try? AXWindows.focused(app.processIdentifier, Windows.onScreen()) else { continue }
            var reader = TreeReader<Element>(limits: TreeLimits(count: 300, seconds: 1)) { _, _, _ in "" }
            _ = reader.read([window])
            // Ready when there is a page with something in it, and it stopped growing.
            if let page = reader.elements.firstIndex(where: { $0.role == "WebArea" }), page + 1 < reader.elements.count, reader.elements.count == size { return }
            size = reader.elements.count
        }
    }
}
