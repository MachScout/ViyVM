import AppKit

/// Quitting from the Dock or the menu only hides the window: the VM is somebody's work. The end of the session shuts the guest down properly.
@MainActor final class QuitGuard: NSObject, NSApplicationDelegate {
    private let host: VMHost
    init(_ host: VMHost) { self.host = host }

    /// macOS gives a reason only when it quits programs for a logout, a restart or a shutdown.
    static func isEndOfSession(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Self.isEndOfSession(NSAppleEventManager.shared().currentAppleEvent) else {
            log("asked to quit: the window is hidden, the VM goes on")
            host.screenWindow.hide()
            return .terminateCancel
        }
        log("the session ends: shutting the guest down")
        Task {
            await Control.$trusted.withValue(true) { do { try await host.stop(force: false) } catch { log("\(error)") } }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { if !flag { host.screenWindow.show() }; return true }
}
