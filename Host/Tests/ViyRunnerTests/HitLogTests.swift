import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

private let edit = AppInfo(pid: 2, name: "TextEdit", bundleID: "com.apple.TextEdit")

/// Looks use one gate for the whole runner, so these come one after another.
@Suite(.serialized) @MainActor struct HitLogTests {
    private typealias World = WaitTests.World
    /// Answers late, as a browser does that is asked for the first time.
    @MainActor private final class Slow: WaitSource {
        let world: World; init(_ w: World) { world = w }
        var events: EventLog { world.events }
        var networkCursor: String? { nil }
        func network(_ c: WaitCondition, since: String) throws -> WaitFound? { nil }
        func status(brief: Bool) async -> VMStatus { await world.status(brief: brief) }
        func elements(_ r: ElementsRequest) async throws -> ElementList { asked += 1; try? await Task.sleep(for: .seconds(1)); return try await world.elements(r) }
        func glance() async -> (cells: [UInt8], columns: Int)? { nil }
        func act(_ r: ElementActionRequest) async throws {}
        func shown(_ e: ElementInfo) -> ElementInfo { e }
        func canPaste() throws {}
        func lend(_ text: String) async throws {}
        func takeBack(within: Double) async throws -> PasteResult { PasteResult(taken: true, restored: true) }
        func resolve(_ path: String) async throws -> PanelPlace { PanelPlace(path: path, real: path) }
        func command(_ r: CommandRequest) async throws -> CommandState { throw ViyError(.commandNotFound, "no") }
        func texts(in region: Rect?, enough: @escaping @Sendable ([RecognizedText]) -> Bool) async throws -> [RecognizedText] { [] }
        var asked = 0
    }

    private func element(_ depth: Int, _ role: String, _ name: String?, id: String? = nil, states: [String] = [], actions: [String] = ["press"], _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> ElementInfo {
        ElementInfo(ref: "r-\(name ?? id ?? role)", depth: depth, role: role, name: name, identifier: id, states: states, actions: actions, frame: Rect(x: x, y: y, width: w, height: h))
    }
    private func world() -> World {
        let w = World()
        w.list = ElementList(elements: [element(0, "Window", "Doc", 0, 40, 600, 400), element(1, "Button", "Save", 100, 100, 40, 20), element(1, "TextField", nil, id: "name", states: ["focused"], actions: ["set_value"], 100, 200, 100, 20)], app: edit)
        w.windows = [WindowInfo(id: "w1", app: edit, title: "Doc", frame: Rect(x: 0, y: 40, width: 600, height: 400), layer: 0)]
        return w
    }
    private func run(_ s: any WaitSource, _ hits: HitLog?, _ a: InputAction...) async throws -> Double {
        let began = Date()
        var run = InputRun(plan: InputPlan(width: 1280, height: 800, naturalScrolling: true), source: s, send: { _ in }, interval: 0.02)
        run.hits = hits
        _ = try await run.run(a)
        return Date().timeIntervalSince(began)
    }

    @Test func clicksAndTextsTellWhereTheyWent() async throws {
        let hits = HitLog()
        _ = try await run(world(), hits, .click(x: 110, y: 110), .type("a"), .key("tab"), .type("b"), .clickElement(ElementTarget(name: "Save"), button: .left, count: 1, modifiers: [], ms: 1000), .click(x: 900, y: 700))
        #expect(hits.hits.map(\.action) == [1, 4, 5] && hits.hits.map(\.role) == ["Button", "TextField", "Button"] && hits.done == 6, "\(hits.hits)")
        #expect(hits.hits.allSatisfy { $0.app == "com.apple.TextEdit" && $0.window?.title == "Doc" } && hits.hits[1].id == "name" && hits.hits[0].way == .name)
    }

    @Test func aFailedListTellsHowFarItCame() async throws {
        let hits = HitLog()
        await #expect(throws: ViyError.self) { try await run(world(), hits, .key("escape"), .click(x: 110, y: 110), .clickElement(ElementTarget(name: "Store"), button: .left, count: 1, modifiers: [], ms: 50)) }
        #expect(hits.done == 2 && hits.hits.last?.action == 2)
    }

    @Test func aSlowApplicationHoldsAClickUpOnlyOnce() async throws {
        let slow = Slow(world()), hits = HitLog(), took = try await run(slow, hits, .click(x: 110, y: 110), .click(x: 110, y: 110), .click(x: 110, y: 110))
        #expect(hits.hits.isEmpty && slow.asked == 1)
        #expect(took < 0.95, "\(took)")
        // The late answer opens the gate for others.
        try await Task.sleep(for: .seconds(1.2))
        let next = HitLog()
        _ = try await run(world(), next, .click(x: 110, y: 110))
        #expect(next.hits.count == 1)
    }

    @Test func anIconInTheMenuBarBelongsToItsApplication() async throws {
        let w = world(), other = AppInfo(pid: 9, name: "Clock", bundleID: "com.example.Clock"), hits = HitLog()
        w.windows!.insert(WindowInfo(id: "w9", app: other, frame: Rect(x: 1000, y: 0, width: 30, height: 24), layer: 25), at: 0)
        _ = try await run(w, hits, .click(x: 1010, y: 10))
        #expect(hits.hits == [JournalHit(action: 1, role: "MenuBarItem", way: .role, app: "com.example.Clock", appName: "Clock")], "\(hits.hits)")
    }

    @Test func onlyWhatATestIsMadeFromIsLookedAt() {
        func wants(_ m: String, _ client: String, person: Bool = false) -> Bool { HitLog.wants(Request(id: 1, method: m, params: .object(person ? ["person": .bool(true)] : [:])), client: client) }
        #expect(wants("vm.input", "mcp-1") && wants("vm.element_action", "cli-1") && !wants("vm.input", "test-1") && !wants("vm.input", "app-1", person: true) && !wants("vm.screenshot", "mcp-1"))
    }

    @Test func theJournalHasThemAndTheClientGetsThemBack() async throws {
        let home = Home(url: FileManager.default.temporaryDirectory.appending(path: "hits-\(UUID().uuidString)")); defer { try? FileManager.default.removeItem(at: home.url) }
        let j = RunnerJournal(Journal(JournalHead(.vm, viy: "0", vm: "v"), home: home), home: home), hits = HitLog(), r = Request(id: 1, method: "vm.input", params: .object([:]))
        #expect(throws: ViyError.self) { try j.page(for: "mcp-1") }
        await hits.point(.click(x: 110, y: 110), 1, after: nil, world()); hits.done = 1
        j.add(r, params: r.params, client: "mcp-1", since: Date(), hits: hits)
        j.add(r, params: r.params, client: "mcp-1", since: Date(), error: ViyError(.timeout, "late"), hits: hits)
        j.add(r, params: r.params, client: "test-1", since: Date())
        let page = try j.page(for: "mcp-1")
        #expect(page.entries.map { $0.hits?.count } == [1, 1] && page.entries.map(\.done) == [nil, 1] && page.you == "mcp-1")
    }
}
