import Foundation
import ViyCore
import ViyProtocol

/// Finds out for the journal which elements the actions of one request go to. Only tests made from the journal need it, so it never fails, never
/// tells the client, and holds a click up for not longer than `limit`.
@MainActor final class HitLog {
    /// Set while a request is worked on whose hits are wanted.
    @TaskLocal static var current: HitLog?
    /// Tests know their elements themselves, and a person makes no test.
    nonisolated static func wants(_ r: Request, client: String) -> Bool {
        ["vm.input", "vm.element_action", "vm.type_credential", "vm.wait_for"].contains(r.method) && !client.hasPrefix("test-") && r.params["person"]?.bool != true
    }

    /// Seconds. An answer takes about 0.05; a browser that is asked for the first time takes much longer.
    static let limit = 0.3
    private(set) var hits: [JournalHit] = []
    /// How many actions of the list are done.
    var done = 0

    /// A look that came too late still keeps the application busy, so there is no other one until it is over.
    private static var busy = false

    /// What a person at the screen deals with, with all that `ViyTest` sees of it: it counts by the same list.
    private static func front(_ source: any WaitSource) async throws -> ElementList {
        try await source.elements(ElementsRequest(identified: true, limit: 2000, seconds: limit)).labelled()
    }

    /// Before the mouse goes there, or the keys.
    func point(_ a: InputAction, _ n: Int, after before: InputAction?, _ source: any WaitSource) async {
        let clicked = switch before { case .click, .clickElement: true; default: false }
        let points: [(x: Double, y: Double, to: Bool?)]
        switch a {
        case .click(let x, let y, _, _, _): points = [(x, y, nil)]
        case .drag(let x, let y, let toX, let toY): points = [(x, y, nil), (toX, toY, true)]
        // Where the keys of this request go. After a click in it that is known.
        case .key where n == 1: return await focus(n, source)
        case .type, .secret, .paste: if !clicked { await focus(n, source) }; return
        default: return
        }
        await add(n, source) { source in
            let list = try await Self.front(source), windows = await source.status(brief: false).windows ?? []
            var out: [JournalHit] = []
            for p in points {
                var hit = list.hit(at: (p.x, p.y), windows, hides: source.hides)
                if hit == nil { hit = try await Self.inMenuBar((p.x, p.y), windows, source) }
                hit?.to = p.to
                if let hit { out.append(hit) }
            }
            return out
        }
    }

    /// What was found for an action that names its element.
    func element(_ f: ElementFinder.Found, _ n: Int, _ source: any WaitSource) {
        guard var hit = f.list.hit(ref: f.element.ref, f.windows, hides: source.hides) else { return }
        // A menu bar item is read alone, without its application.
        if hit.app == nil, hit.role == "MenuBarItem" { Self.name(&hit, at: f.point, f.windows) }
        hit.action = n; hits.append(hit)
    }

    /// Before a key: the element that has the focus, or the window in front when that can't be told.
    func focus(_ n: Int, _ source: any WaitSource) async {
        await add(n, source) { source in
            let list = try await Self.front(source), windows = await source.status(brief: false).windows ?? []
            guard let e = list.all.last(where: { $0.states.contains("focused") && !$0.isWindow }) ?? list.elements.first(where: \.isWindow) else { return [] }
            return list.hit(ref: e.ref, windows, hides: source.hides).map { [$0] } ?? []
        }
    }

    /// Before something is done with an element by its ref, or after a wait has found it.
    func ref(_ ref: String, _ source: any WaitSource, _ n: Int = 1) async {
        await add(n, source) { source in
            let list = try await Self.front(source), state = await source.status(brief: false), windows = state.windows ?? []
            if let hit = list.hit(ref: ref, windows, hides: source.hides) { return [hit] }
            // Read alone, so nobody knows what else there is. The items of closed menus are those of the application in front.
            let alone = try await source.elements(ElementsRequest(ref: ref, depth: 0, limit: 1, seconds: Self.limit))
            guard var hit = alone.hit(ref: ref, windows, hides: source.hides) else { return [] }
            hit.partly = true
            if hit.role == "MenuItem" { hit.app = state.activeApp?.bundleID; hit.appName = state.activeApp?.name }
            if hit.role == "MenuBarItem", let f = alone.elements[0].frame { Self.name(&hit, at: (f.x + f.width / 2, f.y + f.height / 2), windows) }
            return [hit]
        }
    }

    /// An icon in the menu bar belongs to the application of its window; the only one it has, as far as anybody knows here.
    private static func name(_ hit: inout JournalHit, at p: (x: Double, y: Double), _ windows: [WindowInfo]) {
        guard let owner = icon(at: p, windows) else { return }
        hit = JournalHit(action: hit.action, role: "MenuBarItem", way: .role, app: owner.bundleID, appName: owner.name)
    }

    private func add(_ n: Int, _ source: any WaitSource, _ look: @escaping @MainActor (any WaitSource) async throws -> [JournalHit]) async {
        guard !Self.busy else { return }
        Self.busy = true
        let answer = Once()
        Task { let found = try? await look(source); Self.busy = false; answer.give(found) }
        let clock = Task { try await Task.sleep(for: .seconds(Self.limit)); answer.give(nil) }
        let found = await answer.value()
        clock.cancel()
        hits += (found ?? []).map { var h = $0; h.action = n; return h }
    }

    /// The menus of the active application, closed ones without their items, and the icons of others, which are known by their windows.
    private static func inMenuBar(_ p: (x: Double, y: Double), _ windows: [WindowInfo], _ source: any WaitSource) async throws -> JournalHit? {
        guard p.y < 40, !windows.contains(where: { !$0.isMenuBarItem && $0.overlay != true && $0.layer == 0 && $0.frame.contains(p) }) else { return nil }
        if let owner = icon(at: p, windows) { return JournalHit(action: 1, role: "MenuBarItem", way: .role, app: owner.bundleID, appName: owner.name) }
        return try await source.elements(ElementsRequest(scope: .menuBar, depth: 1, limit: 100, seconds: limit)).hit(at: p, [], hides: source.hides)
    }
    /// Assumed, not seen on every version: the window of an icon belongs to its application.
    private static func icon(at p: (x: Double, y: Double), _ windows: [WindowInfo]) -> AppInfo? {
        windows.first { $0.isMenuBarItem && $0.overlay != true && $0.frame.width < 400 && $0.frame.contains(p) }?.app
    }

    /// The first answer counts.
    @MainActor private final class Once {
        private var given: [JournalHit]??, waiting: CheckedContinuation<[JournalHit]?, Never>?
        func give(_ r: [JournalHit]?) { if given == nil { given = .some(r); waiting?.resume(returning: r); waiting = nil } }
        func value() async -> [JournalHit]? { if let given { return given }; return await withCheckedContinuation { waiting = $0 } }
    }
}

extension WaitSource {
    /// Whether a text has the value of an account in it.
    func hides(_ text: String) -> Bool { shown(ElementInfo(ref: "", depth: 0, role: "", name: text)).name != text }
}
