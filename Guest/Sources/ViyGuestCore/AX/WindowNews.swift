import Foundation
import ViyProtocol

/// Decides which titles and focus changes are news. Applications repeat their notifications, and some
/// change the title many times a second.
public struct WindowNews {
    /// A window tells its title at most this often; the last one is never lost.
    static let titlePace = 0.5

    private struct Title { var told: String; var at: Double; var waiting: WindowInfo? }
    private var titles: [String: Title] = [:]
    private var focus: String?
    private var started = false

    public init() {}

    /// When `due` has something to tell.
    public var deadline: Double? { titles.values.compactMap { $0.waiting == nil ? nil : $0.at + Self.titlePace }.min() }

    /// The title a window has now. The first one is where we start from, unless the application said that it changed.
    public mutating func title(of w: WindowInfo, at now: Double, changed: Bool = false) -> GuestEvent? {
        guard let title = w.title else { return nil }
        guard var t = titles[w.id] else {
            titles[w.id] = Title(told: title, at: changed ? now : now - Self.titlePace)
            return changed ? GuestEvent(.windowTitleChanged, source: .ax, app: w.app, window: w) : nil
        }
        defer { titles[w.id] = t }
        if t.told == title { t.waiting = nil; return nil }
        guard now - t.at >= Self.titlePace else { t.waiting = w; return nil }
        t = Title(told: title, at: now)
        return GuestEvent(.windowTitleChanged, source: .ax, app: w.app, window: w)
    }

    public mutating func due(at now: Double) -> [GuestEvent] {
        titles.values.compactMap(\.waiting).sorted { $0.id < $1.id }.compactMap { title(of: $0, at: now) }
    }

    /// The window that has the focus now, nil when there is none.
    public mutating func focused(_ w: WindowInfo?, at now: Double, source: GuestEvent.Source = .ax) -> GuestEvent? {
        defer { focus = w?.id; started = true }
        guard let w, w.id != focus, started else { return nil }
        // Clients read the title in this event, so it counts as told.
        if let title = w.title { titles[w.id] = Title(told: title, at: now - Self.titlePace) }
        return GuestEvent(.windowFocused, source: source, app: w.app, window: w)
    }

    /// Forgets windows that are gone.
    public mutating func keep(_ ids: Set<String>) { titles = titles.filter { ids.contains($0.key) } }
}
