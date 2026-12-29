import Foundation
import ViyGuestCore
import ViyProtocol

/// Tells about applications that crashed, from the reports macOS writes some seconds later: a crash itself looks like any other end.
enum CrashReports {
    private static let queue = DispatchQueue(label: "com.machscout.viyvm.guest-tools.crashes", qos: .utility)
    // Only touched on the queue.
    nonisolated(unsafe) private static var folders: [CrashFolder] = []
    nonisolated(unsafe) private static var timer: (any DispatchSourceTimer)?

    static func start(_ send: @escaping @Sendable (GuestEvent) -> Void) {
        queue.async {
            // The second is for what runs as root, such as a system extension of an application. An administrator may read it.
            folders = [NSHomeDirectory() + "/Library/Logs/DiagnosticReports", "/Library/Logs/DiagnosticReports"].map(CrashFolder.init)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
            t.setEventHandler { for i in folders.indices { folders[i].look().forEach(send) } }
            t.resume(); timer = t
        }
    }
}
