import AppKit
import ViyGuestCore
import ViyProtocol

/// Collects events of the session and sends them on.
@MainActor final class Watcher {
    private let send: (GuestEvent) -> Void
    private var tracker = WindowTracker()
    private var followed: Set<String> = []
    private var scheduled: Timer?

    /// Signals come in bursts while a window moves; the list is read at most this often.
    private static let pace = 0.03

    init(send: @escaping (GuestEvent) -> Void) { self.send = send }

    func start() {
        SkyLight.shared.watch { [weak self] in MainActor.assumeIsolated { self?.look(in: Self.pace, .sls) } }
        look(.diff)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look(.diff) } }
        RunLoop.main.add(timer, forMode: .common)

        let center = NSWorkspace.shared.notificationCenter
        let apps: [(Notification.Name, EventType)] = [
            (NSWorkspace.didLaunchApplicationNotification, .appLaunched), (NSWorkspace.didTerminateApplicationNotification, .appTerminated),
            (NSWorkspace.didActivateApplicationNotification, .appActivated),
        ]
        for (name, type) in apps {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                if type == .appTerminated { BrowserSupport.forget(a.processIdentifier) }
                let event = GuestEvent(type, source: .workspace, app: AppInfo(a))
                MainActor.assumeIsolated { self?.send(event) }
            }
        }
        for (name, type) in [("com.apple.screenIsLocked", EventType.sessionLocked), ("com.apple.screenIsUnlocked", .sessionUnlocked)] {
            DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.send(GuestEvent(type, source: .workspace)) }
            }
        }
    }

    func givenUp(_ id: String) { tracker.givenUp(id).map(send) }

    private func look(in delay: Double, _ source: GuestEvent.Source) {
        guard scheduled == nil else { return }
        let t = Timer(timeInterval: max(0.001, delay), repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.scheduled = nil; self?.look(source) } }
        scheduled = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func look(_ source: GuestEvent.Source) {
        let windows = Windows.onScreen(), now = ProcessInfo.processInfo.systemUptime
        tracker.update(windows, at: now, source: source, exists: Windows.exists).forEach(send)
        let ids = Set(windows.map(\.id))
        if ids != followed { followed = ids; SkyLight.shared.follow(ids.compactMap { UInt32($0.dropFirst()) }) }
        if let deadline = tracker.deadline { look(in: deadline - now + 0.005, source) }
    }
}
