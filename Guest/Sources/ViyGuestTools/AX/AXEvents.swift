import AppKit
import ViyGuestCore
import ViyProtocol

/// Focus, titles, sheets and menus. Works on a thread of its own: an application that hangs may hold up
/// these events, but not the ones about windows.
final class AXEvents: @unchecked Sendable {
    private let send: @Sendable (GuestEvent) -> Void
    /// Told the id of a window that its application gave up, though the window server still has it. Set before the start.
    var onGivenUp: @Sendable (String) -> Void = { _ in }
    // Everything below belongs to the thread.
    private var loop: CFRunLoop?
    private var observers: [Int32: AXObserver] = [:]
    /// Applications that did not accept an observer yet: when to try again, and how often it failed.
    private var failed: [Int32: (next: Double, times: Int)] = [:]
    private var news = WindowNews()
    private var again: CFRunLoopTimer?
    private var lastAsked: Int32 = 0

    private static let notifications = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXTitleChangedNotification, kAXSheetCreatedNotification,
                                        kAXMenuOpenedNotification, kAXMenuClosedNotification]

    init(send: @escaping @Sendable (GuestEvent) -> Void) { self.send = send }

    func start() {
        Thread.detachNewThread { [self] in
            loop = CFRunLoopGetCurrent()
            let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent(), 1, 0, 0) { [weak self] _ in self?.tick() }
            CFRunLoopAddTimer(loop, timer, .commonModes)
            CFRunLoopRun()
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self?.onThread { $0.tick() } }
        }
    }

    /// A new window: its title is read now, so that nobody has to wait for it later.
    func learn(_ e: GuestEvent) {
        guard let pid = e.window?.app.pid, e.window?.mayHaveTitle == true else { return }
        onThread { me in if AXIsProcessTrusted() { me.titles(of: pid, Windows.onScreen()) } }
    }

    /// A window left the screen and still lives. Whether it was closed, its application knows. It is asked up to three times, and not at once: on its way to the
    /// full screen a window is gone for a moment too.
    func left(_ w: WindowInfo, pauses: ArraySlice<Double> = [0.4, 0.6, 2]) {
        guard w.mayHaveTitle, let pause = pauses.first else { return }
        onThread { me in me.after(pause) { me in
            guard AXIsProcessTrusted(), let number = UInt32(w.id.dropFirst()), SkyLight.shared.isOrderedIn(number) == false else { return }
            if AXWindows.has(w.id, w.app.pid) == false { me.onGivenUp(w.id) } else { me.left(w, pauses: pauses.dropFirst()) }
        } }
    }

    private func onThread(_ work: @escaping @Sendable (AXEvents) -> Void) {
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { work(self) }
        CFRunLoopWakeUp(loop)
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Follows new applications and looks for what no notification told.
    private func tick() {
        // The permission may come while we run.
        guard AXIsProcessTrusted() else { return }
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited && $0.processIdentifier > 0 }
        let pids = Set(running.map(\.processIdentifier))
        for (pid, o) in observers where !pids.contains(pid) {
            CFRunLoopRemoveSource(loop, AXObserverGetRunLoopSource(o), .commonModes); observers[pid] = nil
        }
        failed = failed.filter { pids.contains($0.key) }
        for pid in pids where observers[pid] == nil && failed[pid]?.next ?? 0 <= Self.now { observe(pid) }

        let listed = Windows.onScreen()
        news.keep(Set(listed.map(\.id)))
        AXWindows.keep(Set(listed.map(\.id)))
        // Also where the first title of a window is learned.
        let front = AXWindows.activeApp(listed)?.processIdentifier
        if let front { titles(of: front, listed) }
        // The others tell their titles by themselves; one of them is asked each second in case it did not.
        let others = Set(listed.filter(\.mayHaveTitle).map(\.app.pid)).subtracting([front ?? 0, getpid()]).sorted()
        if let next = others.first(where: { $0 > lastAsked }) ?? others.first { lastAsked = next; titles(of: next, listed) }
        focus(.diff, listed)
        tellDue()
    }

    private func observe(_ pid: Int32) {
        var made: AXObserver?
        let callback: AXObserverCallback = { _, element, name, me in
            Unmanaged<AXEvents>.fromOpaque(me!).takeUnretainedValue().handle(Element(element), name as String)
        }
        guard AXObserverCreate(pid, callback, &made) == .success, let o = made else { return retry(pid) }
        let app = AXUIElementCreateApplication(pid), me = Unmanaged.passUnretained(self).toOpaque()
        var any = false
        for n in Self.notifications {
            switch AXObserverAddNotification(o, app, n as CFString, me) {
            case .success, .notificationAlreadyRegistered: any = true
            // Still starting, or hung: all of it is tried again.
            case .cannotComplete: return retry(pid)
            default: break
            }
        }
        guard any else { return retry(pid) }
        CFRunLoopAddSource(loop, AXObserverGetRunLoopSource(o), .commonModes)
        observers[pid] = o; failed[pid] = nil
    }

    private func retry(_ pid: Int32) {
        let times = (failed[pid]?.times ?? 0) + 1
        failed[pid] = (Self.now + (times < 10 ? 0.5 : 30), times)
    }

    private func handle(_ element: Element, _ name: String) {
        guard let pid = element.pid else { return }
        let listed = Windows.onScreen()
        func app() -> AppInfo { NSRunningApplication(processIdentifier: pid).map(AppInfo.init) ?? AppInfo(pid: pid, name: "?") }
        switch name {
        case kAXTitleChangedNotification:
            // Buttons and menus have titles too.
            guard (try? element.read(kAXRoleAttribute)) as? String == kAXWindowRole else { return }
            titles(of: pid, listed, changed: element)
        case kAXSheetCreatedNotification:
            sheet(element, app(), listed)
        case kAXMenuOpenedNotification, kAXMenuClosedNotification:
            // Applications are busy at this moment, so one missed answer is not the end.
            var title: String?
            for _ in 0..<4 where title == nil {
                do { title = try element.facts().name ?? element.element(kAXParentAttribute)?.facts().name; break } catch AXFailure.timeout { continue } catch { break }
            }
            send(GuestEvent(name == kAXMenuOpenedNotification ? .menuOpened : .menuClosed, source: .ax, app: app(), details: title))
        default: focus(.ax, listed)
        }
        tellDue()
    }

    private func sheet(_ element: Element, _ app: AppInfo, _ listed: [WindowInfo], attempts: Int = 5) {
        // The window it belongs to; the sheet may not know that yet.
        let windows = AXWindows.of(app.pid, listed: listed), parent = try? element.element(kAXParentAttribute)
        let main = attempts == 0 ? try? Element(pid: app.pid).element(kAXMainWindowAttribute) : nil
        let found = windows.first { $0.element == parent } ?? windows.first { $0.element == main }
        var window = listed.first { $0.id == found?.id }
        if window == nil, attempts > 0 { return after(0.1) { $0.sheet(element, app, Windows.onScreen(), attempts: attempts - 1) } }
        window?.title = found?.title
        send(GuestEvent(.sheetOpened, source: .ax, app: app, window: window, details: (try? element.facts())?.name))
    }

    private func titles(of pid: Int32, _ listed: [WindowInfo], changed: Element? = nil) {
        for f in AXWindows.of(pid, listed: listed) {
            guard var w = listed.first(where: { $0.id == f.id }) else { continue }
            w.title = f.title
            if let e = news.title(of: w, at: Self.now, changed: f.element == changed) { send(e) }
        }
    }

    private func focus(_ source: GuestEvent.Source, _ listed: [WindowInfo], attempts: Int = 5) {
        guard let app = AXWindows.activeApp(listed) else { return }
        let pid = app.processIdentifier
        // No answer is not the same as no window.
        guard let answer = try? AXWindows.focused(pid, listed) as Element?? else { return }
        guard let focused = answer else { _ = news.focused(nil, at: Self.now); return }
        let found = AXWindows.of(pid, listed: listed, also: focused).first { $0.element == focused }
        guard var w = listed.first(where: { $0.id == found?.id }) else {
            // A window that is still opening or moving has two frames for a moment.
            if attempts > 0 { after(0.15) { $0.focus(source, Windows.onScreen(), attempts: attempts - 1) } }
            return
        }
        w.title = found?.title; w.focused = true
        if let e = news.focused(w, at: Self.now, source: source) { send(e) }
    }

    private func after(_ seconds: Double, _ work: @escaping (AXEvents) -> Void) {
        let t = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + seconds, 0, 0, 0) { [weak self] _ in if let self { work(self) } }
        CFRunLoopAddTimer(loop, t, .commonModes)
    }

    private func tellDue() {
        news.due(at: Self.now).forEach(send)
        if let again { CFRunLoopTimerInvalidate(again) }
        again = nil
        guard let deadline = news.deadline else { return }
        let t = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + max(0.01, deadline - Self.now + 0.005), 0, 0, 0) { [weak self] _ in self?.tellDue() }
        again = t
        CFRunLoopAddTimer(loop, t, .commonModes)
    }
}
