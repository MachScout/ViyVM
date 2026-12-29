import ViyCore
import ViyProtocol

/// Answers what macOS asks on its screen after a request to shut down, until the VM is off or `goesOn` says that nobody waits any more.
@MainActor struct ShutDownClicker {
    var inRecovery: () -> Bool
    /// Asked again after everything that takes time: once `viy stop` has given up, a click would land in somebody's work.
    var goesOn: () -> Bool
    /// Shuts down through the guest tools. False when they are not there.
    var viaTools: () async -> Bool
    var texts: () async -> [RecognizedText]?
    /// Repeats the request.
    var ask: () -> Void
    var click: (_ x: Double, _ y: Double) async -> Void
    /// Before each click on "Shut Down", with whether Setup Assistant has said that it is not finished.
    var found: (_ unfinished: Bool) -> Void
    var pace = 1.0

    func run() async {
        var menuOpen = false
        for i in 1... {
            try? await Task.sleep(for: .seconds(pace))
            guard goesOn() else { return }
            // They come when the VM was asked while macOS was still starting.
            if await viaTools() { return }
            guard goesOn(), let texts = await texts(), goesOn() else { if goesOn() { continue }; return }
            if let b = ShutDownDialog.find(in: texts) ?? (inRecovery() ? ShutDownDialog.inRecovery(texts).map { ($0.x, $0.y, false) } : nil) {
                found(b.unfinished)
                await click(b.x, b.y)
            } else if inRecovery() {
                // An application may have closed the menu, so every other time.
                if !texts.isEmpty { menuOpen.toggle(); if menuOpen { await click(ShutDownDialog.appleMenu.x, ShutDownDialog.appleMenu.y) } }
            } else if i % 5 == 0 {
                // Setup Assistant takes the first request for a key that ends its "hello", and while macOS starts nobody hears it.
                ask()
            }
        }
    }
}

/// macOS Recovery has no guest tools that would tell when it is there.
enum RecoveryScreen {
    /// Until something can be read on the screen, and it has stopped changing: before that there is only the Apple logo, and then the screen fades in.
    /// False when it was over before.
    @MainActor static func appears(runs: () -> Bool, over: () -> Bool, pace: Double = 0.5, read: () async -> [String]?) async -> Bool {
        var last: [String] = []
        while !over() {
            // Reading takes a while, and the VM may have been paused or stopped since.
            if runs(), let now = await read(), runs(), !over() {
                if !now.isEmpty, now == last { return true }
                last = now
            }
            try? await Task.sleep(for: .seconds(pace))
        }
        return false
    }
}
