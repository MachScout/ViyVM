import ViyProtocol

/// The screen as one observer saw it.
struct Look: Equatable {
    struct Part: Equatable {
        var window: WindowInfo?, app: AppInfo?
        var elements: [ElementInfo]
        var truncated: [String]
        init(_ l: ElementList) {
            window = l.window; app = l.app; elements = l.elements
            truncated = l.truncated + (l.unresponsive.isEmpty ? [] : ["no_answer"])
        }
        var key: String { window?.id ?? "app \(app?.pid ?? 0)" }
    }
    var activeApp: AppInfo?
    var windows: [WindowInfo]
    var parts: [Part]
    var accessibility: Bool

    init(_ list: WindowList, _ elements: ElementList?) {
        activeApp = list.activeApp; accessibility = list.accessibility
        // The clock and the clear windows change all the time and mean nothing.
        windows = list.windows.filter { !$0.isMenuBarItem && $0.overlay != true && $0.layer >= 0 }
        parts = elements.map { [$0] + ($0.floating ?? []) }?.filter { !$0.elements.isEmpty }.map(Part.init) ?? []
    }
    var focused: WindowInfo? { windows.first { $0.focused == true } }

    /// What was seen earlier in windows that are still there but not in front stays known.
    func remembering(_ old: Look?) -> Look {
        guard let old else { return self }
        var out = self
        let now = Set(parts.map(\.key)), there = Set(windows.map(\.id))
        out.parts += old.parts.filter { !now.contains($0.key) && $0.window.map { there.contains($0.id) } == true }
        return out
    }

    /// Everything that is different from `old`; without it everything that is there.
    func changes(from old: Look?) -> ScreenChanges {
        var out = ScreenChanges(first: old == nil, accessibility: accessibility)
        guard let old else {
            out.activeApp = activeApp; out.focused = focused
            out.windows = windows.filter(\.isVisible).map { WindowChange(.appeared, $0) }
            out.contents = parts.map { Self.whole($0) }
            return out
        }
        if activeApp?.pid != old.activeApp?.pid { out.activeApp = activeApp; out.previousApp = old.activeApp }
        if focused?.id != old.focused?.id { out.focused = focused; out.previousFocused = old.focused }
        out.windows = windowChanges(old)
        for p in parts {
            guard let before = old.parts.first(where: { $0.key == p.key }) else { out.contents.append(Self.whole(p)); continue }
            let c = Self.compare(before, p)
            if !c.isEmpty { out.contents.append(c) }
        }
        return out
    }

    private func windowChanges(_ old: Look) -> [WindowChange] {
        let before = Dictionary(old.windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), now = Set(windows.map(\.id))
        var out: [WindowChange] = []
        for w in windows {
            guard let o = before[w.id] else { out.append(.init(.appeared, w)); continue }
            if o.frame != w.frame { out.append(.init(.moved, w, from: o.frame)) }
            // A title that could not be read is no news.
            if let t = w.title, let was = o.title, t != was { out.append(.init(.retitled, w, oldTitle: was)) }
            if o.isVisible != w.isVisible { out.append(.init(w.isVisible ? .uncovered : .covered, w)) }
        }
        return out + old.windows.filter { !now.contains($0.id) }.map { .init(.gone, $0) }
    }

    private static func whole(_ p: Part) -> ContentChange {
        var c = ContentChange(window: p.window, app: p.app, new: true)
        c.added = p.elements; c.truncated = p.truncated
        return c
    }

    static func compare(_ old: Part, _ new: Part) -> ContentChange {
        var c = ContentChange(window: new.window, app: new.app, new: false)
        c.truncated = new.truncated
        let before = Dictionary(old.elements.map { ($0.ref, $0) }, uniquingKeysWith: { a, _ in a }), now = Set(new.elements.map(\.ref))
        // An element that was not read may still be there.
        var gone = new.truncated.isEmpty ? old.elements.filter { !now.contains($0.ref) } : []
        for e in new.elements {
            if let o = before[e.ref] {
                var same = o
                same.frame = e.frame; same.depth = e.depth
                if same != e { c.changed.append(.init(before: o, after: e)) } else if o.frame != e.frame { c.moved += 1 }
            } else if let i = gone.firstIndex(where: { $0.role == e.role && $0.subrole == e.subrole && $0.frame == e.frame && $0.frame != nil }) {
                // An element with another name gets another ref, but for whoever looks it is the same one.
                c.changed.append(.init(before: gone.remove(at: i), after: e))
            } else if old.truncated.isEmpty || !e.states.isEmpty || e.name != nil || e.value != nil { c.added.append(e) }
        }
        c.removed = gone
        return c
    }
}
