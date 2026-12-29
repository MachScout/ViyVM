import Foundation
import ViyCore
import ViyProtocol

/// Waits until a person could click an element: it is there, the only one that fits, enabled, at rest, and nothing covers it.
@MainActor struct ElementFinder {
    let source: any WaitSource
    var interval = 0.1
    /// Turns the wheel over a point by so many pixels, below zero for what is above. For menus, which nothing else scrolls.
    var wheel: ((_ x: Double, _ y: Double, _ pixels: Int) async throws -> Void)?
    static let limit = 5.0
    /// Several that fit may be two windows changing places; after this long they are not.
    static let several = 0.5
    /// How often one element is scrolled into sight: a list may load more and push it out again.
    static let scrolls = 3

    /// Scrolling may use up the time, and an element that has just come into view is looked at twice before the click.
    static let afterScrolling = 1.0

    /// The one with the whole name may be about to come: "Allow" must not click "Allow all" in the window behind it.
    static let partsAfter = 1.0

    struct Found { var element: ElementInfo; var point: (x: Double, y: Double); var seconds: Double; var list: ElementList; var windows: [WindowInfo] }

    func find(_ t: ElementTarget, within: Double = limit) async throws -> Found {
        let began = ContinuousClock.now
        func passed() -> Double { began.duration(to: .now) / .seconds(1) }
        // The last look, when nothing in it was fit.
        var before: ElementInfo?, scrolling = Scrolling(), severalSince: Double?, why = "", nothing: ElementTree?, end = within
        while true {
            let looked = passed()
            do {
                let list = try await look(t).labelled(), tree = ElementTree(list.all), found = t.matches(in: tree, parts: looked >= min(Self.partsAfter, within))
                if found.count < 2 { severalSince = nil }
                nothing = nil
                switch found.count {
                case 0:
                    before = nil; nothing = tree
                    why = list.truncated.isEmpty && list.unresponsive.isEmpty ? "" : ", but not all of them could be read"
                case 1:
                    scrolling.mayStart = looked < within; scrolling.done = false
                    let place = try await place(of: found[0], in: tree, before: before, &scrolling)
                    if scrolling.done { end = max(within, passed() + Self.afterScrolling) }
                    before = tree.elements[found[0]]
                    switch place {
                    case .free(let p, let windows): return Found(element: before!, point: p, seconds: (passed() * 100).rounded() / 100, list: list, windows: windows)
                    case .not(let reason): why = reason
                    }
                default:
                    before = nil
                    if severalSince == nil { severalSince = looked }
                    if looked - severalSince! >= Self.several || looked >= within {
                        let windows = await source.status(brief: false).windows ?? []
                        throw ViyError(.elementAmbiguous, "\(found.count) elements fit \(t.words), and none was clicked:\n" + shown(tree).told(found, windows),
                                       hint: "Add role, id, row or scope, or give the ref of one.")
                    }
                }
            } catch let e as ViyError where [.timeout, .guestNotConnected, .windowNotFound].contains(e.code) { before = nil; nothing = nil; why = e.message } catch var e as ViyError where e.code == .accessibilityNotGranted {
                e.hint = #"Use an image made with it, or x and y. {"action":"wait","for":{"kind":"text","text":"…"}} waits for a text on the screen and tells its place."#
                throw e
            }
            guard passed() < end else { break }
            // A slow application is not asked all the time.
            try await Task.sleep(for: .seconds(min(max(interval, min(0.5, passed() - looked)), max(0.01, end - passed()))))
        }
        var near: [String] = [], hints: [String] = []
        if let nothing { let m = t.missing(in: shown(nothing)); near = m.near; why = m.why + why; hints = m.hint.map { [$0] } ?? [] }
        if t.scope == nil, t.ref == nil { hints.append("Only the focused window and what lies above it were searched; scope screen looks everywhere.") }
        throw ViyError(.elementNotFound, "\(t.words): \(why) after \(Self.short(within)) s." + Self.thereAre(near),
                       hint: hints.isEmpty ? nil : hints.joined(separator: " "))
    }

    /// Without what was typed for an account. This comes before a text is cut: a part of it would not be known any more.
    private func shown(_ tree: ElementTree) -> ElementTree { ElementTree(tree.elements.map(source.shown)) }

    private struct Scrolling { var ref = "", times = 0, mayStart = true, done = false, menu = MenuWheel() }

    /// An open menu goes with the wheel by a whole item for each pixel, and on macOS 13 by one item for ten. Each turn is measured, so that others work too.
    private struct MenuWheel {
        var ref = "", place = 0.0, sent = 0, rate = 0.0, turns = 0
        static let most = 8

        /// False when all the turns for this item were in vain.
        func helps(_ e: ElementInfo) -> Bool { ref != e.ref || turns < Self.most }

        /// Pixels to turn by for an item that is `away` from where it can be clicked.
        mutating func next(_ e: ElementInfo, _ away: Double, slow: Bool) -> Int {
            let place = e.frame?.y ?? 0
            if ref != e.ref { self = MenuWheel(ref: e.ref, rate: slow ? 2.2 : 22) } else if sent != 0 {
                let moved = abs(place - self.place)
                rate = moved > 1 ? moved / Double(abs(sent)) : rate / 4
            }
            turns += 1; self.place = place
            sent = min(max(Int((abs(away) / rate).rounded()), 1), 600) * (away < 0 ? -1 : 1)
            return sent
        }
    }

    /// For a ref the list has what the element lies in too: without that nobody can tell whether it can be seen, and a click would land on whatever is there.
    private func look(_ t: ElementTarget) async throws -> ElementList {
        do {
            let list = try await source.elements(ElementsRequest(scope: t.scope, identified: t.id == nil ? nil : true, limit: 5000, seconds: 3))
            guard let ref = t.ref, !list.all.contains(where: { $0.ref == ref }) else { return list }
        } catch let e as ViyError where t.ref != nil && e.code == .windowNotFound {}
        // The guest knows it, or says that it is gone.
        let alone = try await source.elements(ElementsRequest(ref: t.ref, depth: 0, limit: 1, seconds: 3))
        guard let e = alone.elements.first else { return alone }
        // The menu bar and the icons in it lie in nothing.
        if e.role == "MenuBarItem" { return alone }
        for scope in [ElementsRequest.Scope.screen, .menuBar] where scope != t.scope && (scope == .screen || e.role == "MenuItem") {
            let list = try await source.elements(ElementsRequest(scope: scope, identified: e.role == "Group" ? true : nil, limit: 5000, seconds: 3))
            if list.all.contains(where: { $0.ref == t.ref }) { return list }
        }
        throw ViyError(.windowNotFound, "it is there, but not in what can be read of the screen, so nobody can tell what lies over it")
    }

    private enum Place { case free((x: Double, y: Double), [WindowInfo]), not(String) }

    /// Where a person could click it now, or what keeps them from it.
    private func place(of i: Int, in tree: ElementTree, before: ElementInfo?, _ scrolling: inout Scrolling) async throws -> Place {
        let e = tree.elements[i], around = tree.around(i)
        if e.states.contains("disabled") { return .not("it is disabled") }
        guard let frame = e.frame, frame.width > 0, frame.height > 0 else { return .not("it has no place on the screen") }
        // A menu, a window or a sheet that is opening still moves.
        guard let before, before.ref == e.ref, before.frame == frame else { return .not("it moves") }
        let state = await source.status(brief: false)
        // Where the wheel does nothing, the application may only tell a wrong frame for its menu.
        if let wheel, let hidden = tree.hiddenInMenu(i), scrolling.menu.helps(e) {
            if scrolling.mayStart {
                try await wheel(hidden.x, hidden.y, scrolling.menu.next(e, hidden.by, slow: state.guest["session"]?.os?.hasPrefix("13.") == true)); scrolling.done = true
            }
            return .not("it is scrolled out of sight in its menu")
        }
        guard let p = e.visiblePoint(in: around, on: state.display) else {
            if e.visiblePoint(in: around) != nil { return .not("it lies outside of the screen") }
            // The guest finds a way through the scroll areas around it. Older guest tools only know elements that offer it themselves.
            let can = e.actions.contains(ElementAction.scrollToVisible.rawValue) || around.contains { $0.role == "ScrollArea" }
            if scrolling.ref != e.ref { scrolling.ref = e.ref; scrolling.times = 0 }
            guard can else { return .not("it lies outside of its window") }
            if scrolling.mayStart, scrolling.times < Self.scrolls {
                scrolling.times += 1
                do { try await source.act(ElementActionRequest(ref: e.ref, action: .scrollToVisible)); scrolling.done = true } catch let x as ViyError where [.actionUnsupported, .staleRef, .timeout].contains(x.code) {
                    if x.code == .actionUnsupported { scrolling.times = Self.scrolls }
                }
            }
            return .not("it is scrolled out of sight")
        }
        switch e.cover(at: p, in: around, state.windows ?? []) {
        case .window(let w): return .not("the window \(w.id) of \(w.app.name) covers it")
        // The menu bar has no window on some versions of macOS.
        case .noWindow: return around.contains(where: \.isWindow) ? .not("its window is not on the screen") : .free(p, state.windows ?? [])
        case .none: return .free(p, state.windows ?? [])
        }
    }

    // MARK: Words

    static func thereAre(_ near: [String]) -> String { near.isEmpty ? "" : "\nThere are: " + near.joined(separator: ", ") }
    /// What is there of the kind that was asked for, for an error.
    static func instead(of t: ElementTarget, _ all: [ElementInfo], _ source: any WaitSource) -> String { thereAre(t.missing(in: ElementTree(all.map(source.shown))).near) }

    static func short(_ s: Double) -> String { String(format: s == s.rounded() ? "%.0f" : "%.1f", s) }
}
