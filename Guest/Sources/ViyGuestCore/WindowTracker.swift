import Foundation
import ViyProtocol

/// Turns pictures of the window list into events. Signals only say when to look again, so one change
/// gives one event no matter how many sources noticed it.
public struct WindowTracker {
    public enum Existence: Sendable { case yes, no, unknown }

    /// Movement ends when nothing changed for this long.
    static let quiet = 0.15
    /// A missing window is looked for again after this long before it counts as closed.
    static let closeCheck = 0.1
    /// A new window grows into place on macOS 27: it is told once its frame rests, or after this long.
    static let openingLimit = 1.0

    private struct Entry {
        var info: WindowInfo
        var onScreen = true
        /// Not told yet: when it appeared, and when its frame last changed.
        var opening: (since: Double, last: Double)?
        /// Frame before the current movement, and when it last changed.
        var movement: (from: Rect, last: Double)?
        /// Left the screen at this time and still has to be explained.
        var missingSince: Double?
        var source: GuestEvent.Source
    }
    private var entries: [String: Entry] = [:]
    private var started = false

    public init() {}

    /// When `update` has to run again even without news; nil when nothing is pending.
    public var deadline: Double? {
        entries.values.flatMap { e in [e.opening.map { min($0.last + Self.quiet, $0.since + Self.openingLimit) }, e.movement.map { $0.last + Self.quiet }, e.missingSince.map { $0 + Self.closeCheck }] }.compactMap { $0 }.min()
    }

    /// `windows` is what is on the screen now. `exists` tells whether a window that is not still lives.
    public mutating func update(_ windows: [WindowInfo], at now: Double, source: GuestEvent.Source, exists: (String) -> Existence) -> [GuestEvent] {
        var out: [GuestEvent] = []
        let current = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        for w in windows {
            guard var e = entries[w.id] else {
                // The first list is where we start from, not news.
                entries[w.id] = Entry(info: w, opening: started ? (now, now) : nil, source: source)
                continue
            }
            if let o = e.opening {
                e.missingSince = nil
                if w.frame != e.info.frame { e.opening = (o.since, now) }
                e.info = w
                if now - e.opening!.last >= Self.quiet || now - o.since >= Self.openingLimit { e.opening = nil; out.append(Self.opened(e)) }
                entries[w.id] = e
                continue
            }
            if !e.onScreen { e.onScreen = true; out.append(GuestEvent(.windowShown, source: source, app: w.app, window: w)) }
            e.missingSince = nil
            if w.frame != e.info.frame {
                // The signal says more than the comparison that happened to run in the same movement.
                if e.movement == nil || source == .sls { e.source = source }
                e.movement = (e.movement?.from ?? e.info.frame, now)
            }
            e.info = w
            if let m = e.movement, now - m.last >= Self.quiet { e.movement = nil; out += Self.moved(e, from: m.from) }
            entries[w.id] = e
        }

        for (id, old) in entries.sorted(by: { $0.key < $1.key }) where current[id] == nil {
            var e = old
            if e.onScreen, e.missingSince == nil { e.missingSince = now; if e.opening == nil { e.source = source }; entries[id] = e; continue }
            if let since = e.missingSince, now - since < Self.closeCheck { continue }
            let found = exists(id)
            if e.onScreen {
                if e.opening != nil { e.opening = nil; out.append(Self.opened(e)) }
                if let m = e.movement { e.movement = nil; out += Self.moved(e, from: m.from) }
                e.onScreen = false; e.missingSince = nil
                if found == .yes { out.append(GuestEvent(.windowHidden, source: e.source, app: e.info.app, window: e.info)); entries[id] = e; continue }
            } else if found != .no { continue }
            // Hidden windows are looked after too: they may close without coming back.
            out.append(GuestEvent(.windowClosed, source: e.source, app: e.info.app, window: e.info, confirmed: found == .no))
            entries[id] = nil
        }
        started = true
        return out
    }

    /// The application of a window that left the screen has it no more. So it was closed, though it still lives: macOS 26 keeps it until the application gets its
    /// next event. If it does come back, it counts as a new one.
    public mutating func givenUp(_ id: String) -> GuestEvent? {
        guard let e = entries[id], !e.onScreen else { return nil }
        entries[id] = nil
        return GuestEvent(.windowClosed, source: .ax, app: e.info.app, window: e.info, confirmed: true)
    }

    private static func opened(_ e: Entry) -> GuestEvent { GuestEvent(.windowOpened, source: e.source, app: e.info.app, window: e.info) }

    private static func moved(_ e: Entry, from: Rect) -> [GuestEvent] {
        let to = e.info.frame
        if to == from { return [] }
        let resized = to.width != from.width || to.height != from.height
        return [GuestEvent(resized ? .windowResized : .windowMoved, source: e.source, app: e.info.app, window: e.info, from: from)]
    }
}
