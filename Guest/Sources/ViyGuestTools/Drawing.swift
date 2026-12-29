import AppKit
import ViyGuestCore
import ViyProtocol

/// Changes the screen by something that nobody sees, so that the window server has to make a new picture of it. The runner then knows
/// whether pictures still reach it.
@MainActor enum Drawing {
    /// One point in the corner, above everything, also above an application in full screen. It is so transparent that a color changes by
    /// one or two of 255. No map of the windows has it, for it is too small.
    private static let dot: NSWindow = {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless, backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.maximumWindow)))
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.ignoresMouseEvents = true; w.hasShadow = false; w.isReleasedWhenClosed = false; w.animationBehavior = .none
        w.backgroundColor = .gray; w.alphaValue = 0.01
        return w
    }()
    /// While the window server hangs, each further question would hold one more thread.
    private nonisolated static let one = NSLock()

    nonisolated static func draw() throws -> ScreenDrawn {
        guard one.try() else { throw ViyError(.internalError, "The drawing before this one has not ended.") }
        defer { one.unlock() }
        if let why = ConsoleSession.unseen(.current(), uid: getuid(), displayOff: CGDisplayIsAsleep(CGMainDisplayID()) != 0) { return ScreenDrawn(unseen: why) }
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                dot.orderFrontRegardless()
                // Taken away in the same turn it would now and then never be drawn.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { dot.orderOut(nil) }
            }
        }
        return ScreenDrawn()
    }
}
