import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

private func e(_ depth: Int, _ role: String, _ name: String? = nil, actions: [String] = ["press"], at f: (Double, Double, Double, Double)) -> ElementInfo {
    ElementInfo(ref: "r-\(role)-\(name ?? "")", depth: depth, role: role, name: name, actions: actions, frame: Rect(x: f.0, y: f.1, width: f.2, height: f.3))
}

@Suite @MainActor struct OutOfSightTests {
    private let window = e(0, "Window", "Doc", at: (0, 40, 600, 400))
    private func world(_ elements: ElementInfo...) -> WaitTests.World { world(elements) }
    private func world(_ elements: [ElementInfo]) -> WaitTests.World {
        let w = WaitTests.World(); w.list = ElementList(elements: [window] + elements)
        w.windows = [WindowInfo(id: "w1", app: AppInfo(pid: 2, name: "TextEdit"), title: "Doc", frame: window.frame!, layer: 0)]
        return w
    }
    private func find(_ w: WaitTests.World, _ name: String, within: Double = 2) async throws -> [Double] {
        let f = try await ElementFinder(source: w, interval: 0.02).find(.init(name: name), within: within)
        return [f.point.x, f.point.y]
    }

    @Test func anElementThatDoesNotOfferItIsScrolledToo() async throws {
        let w = world(e(1, "ScrollArea", at: (0, 40, 600, 100)), e(2, "Button", "OK", at: (100, 300, 40, 20)))
        w.onAct = { w.list.elements[2].frame!.y = w.acted.count == 1 ? 200 : 60 }
        #expect(try await find(w, "OK") == [120, 70])
        #expect(w.acted.map(\.action) == [.scrollToVisible, .scrollToVisible])
    }

    @Test func itIsNotTriedForever() async {
        let w = world(e(1, "ScrollArea", at: (0, 40, 600, 100)), e(2, "Button", "OK", at: (100, 300, 40, 20)))
        await #expect { try await find(w, "OK", within: 2) } throws: { ($0 as? ViyError)?.message.contains("scrolled out of sight") == true }
        // How many looks fit into the time depends on the Mac; the first scroll comes after the second look.
        #expect((1...3).contains(w.acted.count))
        // Where nothing scrolls there is nothing to try.
        let out = world(e(1, "Button", "OK", at: (100, 700, 40, 20)))
        await #expect { try await find(out, "OK", within: 0.2) } throws: { ($0 as? ViyError)?.message.contains("outside of its window") == true }
        #expect(out.acted.isEmpty)
    }

    @Test func anOpenMenuIsNotCutByWhatItsButtonIsIn() async throws {
        // As the menu of the filter in the rules of LuLu: it goes up over the edge of its window.
        let w = world(e(1, "ScrollArea", at: (0, 40, 600, 100)), e(2, "PopUpButton", at: (100, 50, 80, 20)), e(3, "Menu", at: (100, 10, 200, 300)), e(4, "MenuItem", "All Rules", at: (100, 200, 200, 20)))
        #expect(try await find(w, "All Rules") == [200, 210] && w.acted.isEmpty)
        // The list in a popover cuts what is in it.
        let around = [window, e(1, "Popover", at: (0, 0, 900, 900)), e(2, "ScrollArea", at: (0, 0, 900, 50))]
        #expect(e(3, "Row", at: (0, 100, 10, 10)).visiblePoint(in: around) == nil && e(3, "Row", at: (700, 0, 10, 10)).visiblePoint(in: around)?.x == 705)
    }

    /// The menu goes on by `item` for each `step` pixels of the wheel: on macOS 13 for ten, later for one. The rest is how it could be too, and takes more turns.
    @Test(arguments: [("14.6.1", 1, 22.0), ("13.6", 10, 22), ("13.6", 1, 22), ("27.3.1", 10, 22), ("26.6.2", 1, 24), ("26.6.2", 1, 400)]) func aLongMenuIsScrolledToItsItem(_ os: String, _ step: Int, _ item: Double) async throws {
        let w = world([e(1, "PopUpButton", at: (100, 130, 140, 24)), e(2, "Menu", at: (100, 6, 140, 594))] + (0..<60).map { e(3, "MenuItem", "Choice \($0 + 1)", at: (100, Double($0) * 22 - 728, 140, 22)) })
        w.guest["session"] = GuestPart(Hello(role: .session, version: "1", os: os))
        w.windows?.insert(WindowInfo(id: "w2", app: AppInfo(pid: 2, name: "TextEdit"), frame: Rect(x: 100, y: 0, width: 140, height: 606), layer: 101), at: 0)
        var turns = 0
        let finder = ElementFinder(source: w, interval: 0.01) { x, y, pixels in
            #expect(x == 170 && y > 30 && y < 600 && pixels != 0)
            turns += 1
            let first = w.list.elements[3].frame!.y, last = 589 - 59 * 22.0, to = min(max(first - Double(pixels / step) * item, last), 11)
            for i in 3..<63 { w.list.elements[i].frame!.y += to - first }
        }
        for n in [3, 58, 30, 31] {
            turns = 0
            let f = try await finder.find(.init(role: "MenuItem", name: "Choice \(n)"), within: 3)
            #expect(f.element.name == "Choice \(n)" && f.point.y >= 30 && f.point.y <= 576 && turns <= (item > 100 ? 8 : 5))
        }
    }

    @Test func aMenuThatDoesNotFollowTheWheelIsClickedWhereItSaysItIs() async throws {
        // Its frame is wrong, but not that of the item.
        let w = world(e(1, "Menu", at: (100, 300, 140, 30)), e(2, "MenuItem", "Copy", at: (100, 100, 140, 22)))
        var turns = 0
        let f = try await ElementFinder(source: w, interval: 0.01) { _, _, _ in turns += 1 }.find(.init(name: "Copy"), within: 3)
        #expect(f.point == (170, 111) && turns == 8)
        // And what lies outside of the screen can't be clicked at all.
        w.list.elements[2].frame!.y = -90
        await #expect { try await ElementFinder(source: w, interval: 0.01) { _, _, _ in }.find(.init(name: "Copy"), within: 0.5) } throws: { ($0 as? ViyError)?.code == .elementNotFound && ($0 as? ViyError)?.message.contains("outside of the screen") == true }
    }

    @Test func aWindowBeyondTheEdgeIsClickedWhereItCanBeSeen() async throws {
        let w = world(); w.list.elements[0].frame!.x = 1000; w.windows![0].frame.x = 1000
        w.list.elements += [e(1, "Button", "Half", at: (1200, 100, 200, 20)), e(1, "Button", "Gone", at: (1300, 100, 200, 20))]
        #expect(try await find(w, "Half") == [1240, 110])
        await #expect { try await find(w, "Gone", within: 0.2) } throws: { ($0 as? ViyError)?.message.contains("outside of the screen") == true }
    }

    @Test func whatWasTypedForAnAccountIsNotToldEvenInPart() async {
        let w = world(), secret = String(repeating: "0123456789", count: 6)
        var field = e(1, "TextField", at: (10, 60, 100, 20)); field.value = .string(secret); w.list.elements.append(field)
        w.onShow = { var e = $0; if e.value?.string == secret { e.value = .string("‹mail.token›") }; return e }
        await #expect { try await ElementFinder(source: w, interval: 0.01).find(.init(role: "TextField", value: "x"), within: 0.05) } throws: { ($0 as? ViyError)?.message.contains("TextField = \"‹mail.token›\"") == true && !"\($0)".contains("0123") }
    }

    @Test func aSheetIsNotCutByItsWindow() {
        // As the wizard for a new profile in the settings of LuLu: its button lies under the lower edge of the window.
        let around = [window, e(1, "Sheet", at: (50, 80, 500, 460))]
        #expect(e(2, "Button", "Next", at: (450, 500, 80, 24)).visiblePoint(in: around)?.y == 512)
        #expect(e(2, "Button", "Next", at: (450, 560, 80, 24)).visiblePoint(in: around) == nil)
        #expect(e(3, "Row", at: (60, 300, 80, 24)).visiblePoint(in: around + [e(2, "ScrollArea", at: (50, 80, 500, 100))]) == nil)
    }

    @Test(arguments: [
        // An alert of LuLu: the words end long before the middle of the frame, and a click there does nothing.
        ("RadioButton", (537.0, 657.0, 214.0, 18.0), 546.0), ("CheckBox", (666, 290, 67, 17), 674.5),
        // A box without words, a switch, a tab, a row of SwiftUI, a button.
        ("CheckBox", (335, 408, 31, 31), 350.5), ("CheckBox", (100, 100, 38, 18), 119), ("RadioButton", (820, 157, 94, 24), 867),
        ("CheckBox", (426, 354, 398, 37), 625), ("Button", (537, 657, 214, 18), 644),
    ]) func aBoxWithWordsIsClickedOnTheBox(_ role: String, _ frame: (Double, Double, Double, Double), _ x: Double) {
        let p = e(1, role, "Once", at: frame).visiblePoint(in: [e(0, "Window", at: (0, 0, 1280, 800))])
        #expect(p?.x == x && p?.y == frame.1 + frame.3 / 2)
        // With the box out of sight, what is left of the words has to do.
        let half = e(1, role, "Once", at: frame).visiblePoint(in: [e(0, "Window", at: (frame.0 + frame.2 / 2, 0, 1280, 800))])
        #expect(half?.x == frame.0 + frame.2 * 0.75)
    }
}
