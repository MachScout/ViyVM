import Foundation
import IOKit
import ViyProtocol

/// Secure keyboard entry at the screen, also before anyone logs in. Any process can read it, without permissions.
public struct SecureInput: Equatable, Sendable {
    /// Process that holds it, which password fields turn on; nil when it is off.
    public var pid: Int32?
    public var loggedIn: Bool

    public static func current() -> SecureInput {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        return parse(IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, nil, 0)?.takeRetainedValue() as? [[String: Any]] ?? [])
    }

    static func parse(_ users: [[String: Any]]) -> SecureInput {
        let u = users.first { $0["kCGSSessionOnConsoleKey"] as? Bool == true }
        return SecureInput(pid: (u?["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value, loggedIn: ConsoleSession.parse(users) != nil)
    }

    /// Name and bundle of a process, from its path. Works for processes of other users when asked by root.
    public static func owner(_ pid: Int32) -> AppInfo { owner(pid, path: path(pid)) }

    public static func path(_ pid: Int32) -> String {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return String(decoding: buffer.prefix(Int(max(0, n))), as: UTF8.self)
    }

    static func owner(_ pid: Int32, path: String) -> AppInfo {
        guard !path.isEmpty else { return AppInfo(pid: pid, name: "?") }
        let url = URL(fileURLWithPath: path), parts = url.pathComponents
        // …/Name.app/Contents/MacOS/Name
        let bundle = parts.count > 3 && parts[parts.count - 3] == "Contents" ? url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() : nil
        return .seen(pid: pid, name: url.lastPathComponent, bundleID: bundle.flatMap { Bundle(url: $0)?.bundleIdentifier }) { _ in path }
    }
}

public enum FrontWindow {
    /// The front one of an application's windows. Lists and hints that pop up inside a window while one types,
    /// such as AutoFill of Safari, don't take the focus and don't count.
    public static func of(_ own: [WindowInfo]) -> String? {
        own.first { w in !own.contains { $0.frame != w.frame && inside(w.frame, $0.frame) } }?.id
    }

    private static func inside(_ a: Rect, _ b: Rect) -> Bool {
        a.x >= b.x && a.y >= b.y && a.x + a.width <= b.x + b.width && a.y + a.height <= b.y + b.height
    }
}

/// Gives the same token while the focus stays, and another one as soon as anything about it changes.
/// An application that names no element for a moment, as Safari does while a page changes, has not moved the focus yet: meanwhile the token
/// is another one, and when the very same element is named again it is the old one. An element that lost the focus to another one gets a new token.
public final class FocusMemory<Node: AXNode>: @unchecked Sendable {
    public struct Place: Equatable {
        var node: Node?, app: Int32?, secureOwner: Int32?, window: String?
        public init(node: Node?, app: Int32?, secureOwner: Int32?, window: String? = nil) { self.node = node; self.app = app; self.secureOwner = secureOwner; self.window = window }
    }
    private let lock = NSLock()
    private var last: Place?, away: Place?
    private var count = 0, lastCount = 0
    private let run: String
    public init(run: String = String(UInt32.random(in: 0..<(36 * 36 * 36)), radix: 36)) { self.run = run }

    public func token(_ place: Place) -> String {
        lock.lock(); defer { lock.unlock() }
        if place == last { away = nil; return "f\(run)-\(lastCount)" }
        if let away, place == away { return "f\(run)-\(count)" }
        count += 1
        if place.node == nil, let last, last.node != nil, last.app == place.app, last.secureOwner == place.secureOwner { away = place } else { last = place; away = nil; lastCount = count }
        return "f\(run)-\(count)"
    }
}

extension AXNode {
    /// What the field is. Its value is not read.
    public func fieldInfo() throws -> FocusInfo.Field {
        let f = try facts(), text = f.isText
        // Applications may not say whether a field can be changed; a password field always can.
        let editable = text && f.enabled && (f.isSecure || (try? canSetValue()) == true)
        let name = f.name ?? (text ? (try? label()).flatMap { $0 } : nil)
        return .init(role: Self.plain(f.role), name: name.map { String($0.prefix(200)) }, editable: editable, secure: f.isSecure)
    }
    /// From where the page around this element comes. The innermost one counts: a frame gets what is typed into it, and the page around it does not.
    /// Nil when there is none. Empty when it does not come from a server, when it can't be told, or when the way up is longer than any real one.
    public func pageOrigin() throws -> String? {
        var now = self
        for _ in 0..<500 {
            if let address = try now.pageAddress() { return WebOrigin.of(address) ?? "" }
            // Only the application itself has nothing above it. Everywhere else a missing parent is one that can't be read.
            guard let next = try now.related("AXParent") else { return try now.facts().role == "AXApplication" ? nil : "" }
            now = next
        }
        return ""
    }
}
