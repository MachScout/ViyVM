import AppKit
import ViyGuestCore

/// Private window-server calls, looked up at run time. Any of them may be missing on some macOS; then the
/// once-a-second comparison still finds the changes.
final class SkyLight: @unchecked Sendable {
    static let shared = SkyLight()

    private typealias Callback = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?) -> Void
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias Register = @convention(c) (Callback, UInt32, UnsafeMutableRawPointer?) -> Int32
    private typealias Request = @convention(c) (Int32, UnsafePointer<UInt32>, Int32) -> Int32
    private typealias Bounds = @convention(c) (Int32, UInt32, UnsafeMutablePointer<CGRect>) -> Int32
    private typealias Ordered = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Bool>) -> Int32

    private let register: Register?
    private let request: Request?
    private let bounds: Bounds?
    private let ordered: Ordered?
    private let connection: Int32
    // Set once before registering, read by the callback on the main thread.
    nonisolated(unsafe) private static var onSignal: () -> Void = {}

    /// Moved, resized, reordered, level, title-less changes; then created and destroyed; then space changes.
    private static let perWindow: [UInt32] = [804, 806, 807, 808, 811, 815, 816]
    private static let general: [UInt32] = [1325, 1326, 1401, 1508]

    private init() {
        let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
        func find<T>(_ name: String, _: T.Type) -> T? { library.flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: T.self) } }
        register = find("SLSRegisterNotifyProc", Register.self)
        request = find("SLSRequestNotificationsForWindows", Request.self)
        bounds = find("SLSGetWindowBounds", Bounds.self)
        ordered = find("SLSWindowIsOrderedIn", Ordered.self)
        connection = find("SLSMainConnectionID", MainConnection.self)?() ?? 0
        if register == nil || request == nil || bounds == nil || connection == 0 {
            log("SkyLight: register \(register != nil), request \(request != nil), bounds \(bounds != nil), connection \(connection != 0)")
        }
    }

    /// Calls back on the main thread when any window may have changed.
    @MainActor func watch(_ signal: @escaping () -> Void) {
        guard let register, connection != 0 else { return }
        Self.onSignal = signal
        // What the signal carries differs between versions and is not needed: the window list is read again.
        let callback: Callback = { _, _, _, _ in SkyLight.onSignal() }
        for code in Self.perWindow + Self.general {
            let r = register(callback, code, nil)
            if r != 0 { log("SkyLight: event \(code) not available (\(r))") }
        }
    }

    /// Per-window signals come only for the windows of the last request.
    func follow(_ windows: [UInt32]) { if let request, connection != 0, !windows.isEmpty { _ = request(connection, windows, Int32(windows.count)) } }

    func windowExists(_ window: UInt32) -> Bool? {
        guard let bounds, connection != 0 else { return nil }
        var r = CGRect.zero
        return bounds(connection, window, &r) == 0
    }

    /// Of a window that is not on the screen: yes on another desktop; no when it is minimized, hidden with its application, or closed.
    func isOrderedIn(_ window: UInt32) -> Bool? {
        var answer = false
        guard let ordered, connection != 0, ordered(connection, window, &answer) == 0 else { return nil }
        return answer
    }
}
