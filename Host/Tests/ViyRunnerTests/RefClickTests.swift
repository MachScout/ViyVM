import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

/// Answers each kind of request with something else, as a guest does.
@MainActor private final class Guest: WaitSource {
    let events = EventLog(run: "r"), networkCursor: String? = nil
    var front: [ElementInfo] = [], screen: [ElementInfo] = [], menuBar: [ElementInfo] = [], known: [ElementInfo] = [], windows: [WindowInfo] = []
    var asked: [ElementsRequest.Scope?] = [], acted = 0, onAct: () async -> Void = {}
    func status(brief: Bool) async -> VMStatus {
        var s = VMStatus(name: "vm", state: .guestReady, display: Rect(x: 0, y: 0, width: 1000, height: 800), screenSource: nil)
        s.windows = windows
        return s
    }
    func elements(_ r: ElementsRequest) async throws -> ElementList {
        if let ref = r.ref {
            guard let e = (known + front + screen + menuBar).first(where: { $0.ref == ref }) else { throw ViyError(.staleRef, "gone") }
            return ElementList(elements: [e])
        }
        asked.append(r.scope)
        return ElementList(elements: r.scope == .screen ? screen : r.scope == .menuBar ? menuBar : front)
    }
    func network(_ c: WaitCondition, since: String) throws -> WaitFound? { nil }
    func texts(in region: Rect?, enough: @escaping @Sendable ([RecognizedText]) -> Bool) async throws -> [RecognizedText] { [] }
    func glance() async -> (cells: [UInt8], columns: Int)? { nil }
    func act(_ r: ElementActionRequest) async throws { acted += 1; await onAct() }
}

@Suite @MainActor struct RefClickTests {
    private let app = AppInfo(pid: 2, name: "TextEdit")
    private func e(_ depth: Int, _ role: String, _ ref: String, _ f: (Double, Double, Double, Double)) -> ElementInfo {
        ElementInfo(ref: ref, depth: depth, role: role, name: ref, actions: ["press"], frame: Rect(x: f.0, y: f.1, width: f.2, height: f.3))
    }
    private func window(_ id: String, _ f: (Double, Double, Double, Double)) -> WindowInfo { WindowInfo(id: id, app: app, title: id, frame: Rect(x: f.0, y: f.1, width: f.2, height: f.3), layer: 0) }
    private func find(_ g: Guest, _ ref: String, within: Double = 1) async throws -> [Double] {
        let f = try await ElementFinder(source: g, interval: 0.02).find(.init(ref: ref), within: within)
        return [f.point.x, f.point.y]
    }
    private func why(_ g: Guest, _ ref: String) async -> String { do { return "clicked at \(try await find(g, ref))" } catch { return (error as? ViyError)?.message ?? "\(error)" } }

    @Test func aWindowOverItCounts() async throws {
        let g = Guest()
        g.front = [e(0, "Window", "front", (0, 40, 300, 300))]
        g.screen = g.front + [e(0, "Window", "back", (100, 40, 600, 400)), e(1, "Button", "under", (150, 100, 40, 20)), e(1, "Button", "free", (500, 100, 40, 20))]
        g.windows = [window("w1", (0, 40, 300, 300)), window("w2", (100, 40, 600, 400))]
        #expect(await why(g, "under").contains("the window w1 of TextEdit covers it"))
        #expect(try await find(g, "free", within: 5) == [520, 110])
    }

    @Test func aRowOutOfSightIsScrolledFirst() async throws {
        let g = Guest()
        g.screen = [e(0, "Window", "back", (100, 40, 600, 400)), e(1, "ScrollArea", "area", (100, 40, 600, 100)), e(2, "Button", "row", (150, 300, 40, 20))]
        g.windows = [window("w2", (100, 40, 600, 400))]
        #expect(await why(g, "row").contains("scrolled out of sight"))
        // The action takes longer than there is time: it still has a second to be clicked.
        g.onAct = { try? await Task.sleep(for: .seconds(1.1)); g.screen[2].frame!.y = 60 }
        #expect(try await find(g, "row") == [170, 70])
    }

    @Test func withoutItsSurroundingsNothingIsClicked() async throws {
        let g = Guest()
        g.known = [e(0, "Button", "hidden", (10, 10, 40, 20)), e(0, "MenuBarItem", "icon", (900, 1, 40, 22))]
        #expect(await why(g, "hidden").contains("nobody can tell what lies over it"))
        // The icons of the menu bar are in none of the lists and lie in nothing.
        #expect(try await find(g, "icon", within: 5) == [920, 12])
        #expect(await why(g, "long gone") == "gone")
    }

    @Test func anItemOfTheMenuBarIsFoundThere() async throws {
        let g = Guest()
        g.menuBar = [e(0, "MenuBar", "bar", (0, 0, 1000, 24)), e(1, "MenuBarItem", "File", (50, 0, 40, 24)), e(2, "Menu", "menu", (50, 24, 200, 300)), e(3, "MenuItem", "Save", (50, 60, 200, 22))]
        #expect(try await find(g, "Save", within: 5) == [150, 71] && g.asked.contains(.screen) && g.asked.contains(.menuBar))
    }
}
