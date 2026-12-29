import CoreImage
import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

private let edit = AppInfo(pid: 2, name: "TextEdit", bundleID: "com.apple.TextEdit"), other = AppInfo(pid: 3, name: "Other")

private func e(_ depth: Int, _ role: String, _ name: String? = nil, id: String? = nil, value: JSONValue? = nil, states: [String] = [], actions: [String] = ["press"], at f: (Double, Double, Double, Double)? = (100, 100, 40, 20), ref: String = "") -> ElementInfo {
    ElementInfo(ref: ref.isEmpty ? "r-\(role)-\(name ?? id ?? value?.string ?? "")" : ref, depth: depth, role: role, name: name, identifier: id, value: value, states: states, actions: actions, frame: f.map { Rect(x: $0.0, y: $0.1, width: $0.2, height: $0.3) })
}

@Suite struct StillnessTests {
    private func picture(_ changed: Range<Int> = 0..<0, _ shade: UInt8 = 200) -> [UInt8] {
        var p = [UInt8](repeating: 10, count: 100 * 50 * 4)
        for i in changed { p[i * 4] = shade }
        return p
    }

    @Test func littleThingsAndTheClockDoNotCount() {
        let below = 100 * 4
        for (what, still) in [(below..<below + 12, true), (0..<below, true), (below..<below + 13, false)] {
            var s = Stillness(columns: 100)
            s.look(picture(), at: 0); s.look(picture(what), at: 0.9)
            #expect(!s.isStill)
            s.look(picture(what), at: 1)
            #expect(s.isStill == still, "\(what)")
        }
        var s = Stillness(columns: 100)
        s.look(picture(), at: 0); s.look(picture(500..<900, 13), at: 1)
        #expect(s.isStill)
    }

    @Test func aSlowChangeAddsUp() {
        var s = Stillness(columns: 100)
        for i in 0..<30 { s.look(picture(500..<900, UInt8(10 + i)), at: Double(i) / 20) }
        #expect(!s.isStill)
    }

    @Test func theFirstPictureStartsTheTime() {
        var s = Stillness(columns: 100)
        #expect(!s.isStill)
        s.look(nil, at: 3); #expect(!s.isStill)
        s.look(picture(), at: 5); #expect(!s.isStill)
        s.look(picture(), at: 6); #expect(s.isStill)
    }

    @Test func cellsStartAtTheTopLeft() throws {
        let c = CGContext(data: nil, width: 160, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 160, height: 80))
        // Black in the top left; the context counts from below.
        c.setFillColor(red: 0, green: 0, blue: 0, alpha: 1); c.fill(CGRect(x: 0, y: 48, width: 32, height: 32))
        let cells = try #require(ScreenCapture.cells(of: CIImage(cgImage: c.makeImage()!), 20, 10, CIContext()))
        #expect(cells.count == 800 && cells[0] < 20 && cells[10 * 4] > 235 && cells[9 * 20 * 4] > 235)
    }
}

@Suite @MainActor struct InputRunTests {
    private typealias World = WaitTests.World
    @MainActor final class Sent { var steps: [InputStep] = [], refuse = false }
    private let sent = Sent()
    private let window = e(0, "Window", "Doc", at: (0, 40, 600, 400)), save = e(1, "Button", "Save")

    private func world(_ elements: [ElementInfo]) -> World {
        let w = World(); w.list = ElementList(elements: elements)
        w.windows = [WindowInfo(id: "w1", app: edit, title: "Doc", frame: Rect(x: 0, y: 40, width: 600, height: 400), layer: 0)]
        return w
    }
    private func run(_ w: World, menuLimit: Double = 2, _ a: InputAction...) async throws -> InputResult {
        let sent = sent
        return try await InputRun(plan: InputPlan(width: 1280, height: 800, naturalScrolling: true), source: w, send: { s in
            if sent.refuse { throw Control.refusal }
            sent.steps += s
        }, interval: 0.02, menuLimit: menuLimit).run(a)
    }
    private var keys: Int { sent.steps.count { if case .key = $0 { true } else { false } } }
    private var clicks: [[Double]] { sent.steps.compactMap { if case .mouse(.down, let x, let y, _, _) = $0 { [x, y] } else { nil } } }
    private func error(_ body: () async throws -> Void) async -> ViyError? { do { try await body(); return nil } catch { return error as? ViyError } }

    @Test func clicksTheMiddleAndTellsWhat() async throws {
        let r = try await run(world([window, save]), .key("cmd+s"), .clickElement(.init(name: "save"), count: 2))
        #expect(clicks == [[120, 110], [120, 110]] && r.steps?.count == 1 && r.steps?[0].action == 2 && r.steps?[0].element?.name == "Save")
        #expect(r.lines[0].hasPrefix("action 2, after ") && r.lines[0].contains("r-Button-Save Button \"Save\" (press) 100,100 40×20"))
    }

    @Test func plainInputAnswersAsBefore() async throws {
        #expect(try await run(world([]), .click(x: 1, y: 2), .wait(ms: 0)) == InputResult())
        #expect(try JSONValue(encoding: InputResult()) == .object([:]))
    }

    @Test func waitsForTheElement() async throws {
        let w = world([window])
        async let r = run(w, .moveTo(.init(role: "Button", name: "Save")))
        try await Task.sleep(for: .milliseconds(100)); w.list.elements.append(e(1, "Button", "Save", states: ["disabled"]))
        try await Task.sleep(for: .milliseconds(100)); #expect(sent.steps.isEmpty)
        w.list.elements[1].states = []
        #expect(try await r.steps![0].seconds > 0)
        #expect(sent.steps.first == .mouse(.move, x: 120, y: 110, clicks: 0, flags: 0))
    }

    @Test func severalAreNotGuessed() async throws {
        let w = world([window, save, e(1, "Button", "Save", at: (300, 100, 40, 20), ref: "r-2")])
        let x = await error { _ = try await run(w, .key("a"), .clickElement(.init(name: "Save")), .key("b")) }
        #expect(x?.code == .elementAmbiguous && x!.message.contains("Action 2 of 3 failed. Action 1 is done; what comes after it was not.") && x!.message.contains("r-2 Button \"Save\"") && clicks.isEmpty)
        // For a moment there may be two, when one window takes the place of another: until after the first look, however slow the Mac is.
        w.onRead = { w.onRead = {}; w.list.elements.removeLast() }
        _ = try await run(w, .clickElement(.init(name: "Save")))
        _ = try await run(w, .clickElement(.init(ref: "r-Button-Save")))
        #expect(clicks.count == 2)
    }

    @Test func aPartOfTheNameWaitsForTheWholeOne() async throws {
        let w = world([window, e(1, "Button", "Save All", at: (300, 100, 40, 20))])
        // It comes after the first look, however slow the Mac is.
        w.onRead = { w.onRead = {}; w.list.elements.append(save) }
        _ = try await run(w, .clickElement(.init(name: "Save")))
        #expect(clicks == [[120, 110]])
        // It does not come: then the part will do, but not at once.
        w.list.elements.removeLast()
        #expect(try await run(w, .clickElement(.init(name: "Save"))).steps![0].seconds >= 1)
        #expect(clicks.last == [320, 110])
    }

    @Test func whatIsMissingIsToldWithWhatIsThere() async throws {
        let x = await error { _ = try await run(world([window, save, e(1, "CheckBox", "Hide")]), .clickElement(.init(role: "Button", name: "Open"), ms: 50)) }
        #expect(x?.code == .elementNotFound && x!.message.contains("Button \"Open\"") && x!.message.contains("There are: Button \"Save\"") && !x!.message.contains("Hide") && !x!.message.contains("Action 1"))
        #expect(x?.hint?.contains("scope screen") == true)
    }

    @Test func whatAPersonCouldNotClickIsNotClicked() async throws {
        let w = world([window, save])
        w.windows!.insert(WindowInfo(id: "w2", app: other, frame: Rect(x: 90, y: 90, width: 200, height: 200), layer: 0), at: 0)
        #expect(await error { _ = try await run(w, .clickElement(.init(name: "Save"), ms: 100)) }?.message.contains("w2 of Other covers it") == true)
        // Below the end of its list: it is scrolled into sight once, then clicked.
        let far = world([window, e(1, "ScrollArea", at: (0, 40, 600, 100)), e(2, "Button", "Save", actions: ["press", "scroll_to_visible"], at: (100, 300, 40, 20))])
        far.onAct = { far.list.elements[2].frame!.y = 60 }
        _ = try await run(far, .clickElement(.init(name: "Save")))
        #expect(far.acted.map(\.action) == [.scrollToVisible] && clicks == [[120, 70]])
    }

    /// Seen with 27.4 over an empty desktop. The Dock and Notification Center have clear windows over the whole screen.
    @Test func aNotificationIsClicked() async throws {
        func over(_ app: String, _ layer: Int) -> WindowInfo { var w = WindowInfo(id: "w-\(app)", app: AppInfo(pid: 9, name: app), frame: Rect(x: 0, y: 0, width: 1280, height: 800), layer: layer); w.overlay = true; return w }
        var center = e(0, "Window", "Notification Center", at: (0, 0, 1280, 800)); center.subrole = "SystemDialog"
        let w = world([center, e(1, "ScrollArea", at: (528, 0, 752, 708)), e(2, "Group", "Tips", at: (914, 38, 350, 78)), e(3, "Button", "Close", at: (914, 38, 20, 20))])
        let doc = w.windows!; w.windows = [over("Notification Center", 23), over("Dock", 20)]
        _ = try await run(w, .clickElement(.init(name: "Close"), ms: 100))
        // Above a window too, but not under a menu.
        w.windows! += [WindowInfo(id: "w3", app: other, frame: Rect(x: 900, y: 0, width: 300, height: 300), layer: 0)] + doc
        _ = try await run(w, .clickElement(.init(name: "Close"), ms: 100))
        #expect(clicks == [[924, 48], [924, 48]])
        w.windows!.insert(WindowInfo(id: "w4", app: other, frame: Rect(x: 900, y: 20, width: 100, height: 100), layer: 101), at: 0)
        #expect(await error { _ = try await run(w, .clickElement(.init(name: "Close"), ms: 100)) }?.message.contains("w4 of Other covers it") == true)
        // The window of an application over the whole screen, in another space.
        w.list.elements[0].subrole = "StandardWindow"; w.windows = [over("Notification Center", 23)]
        #expect(await error { _ = try await run(w, .clickElement(.init(name: "Close"), ms: 100)) }?.message.contains("its window is not on the screen") == true)
    }

    @Test func withoutAccessibilityItFailsAtOnce() async throws {
        let w = world([]); w.accessibility = false
        let began = ContinuousClock.now
        let x = await error { _ = try await run(w, .clickElement(.init(name: "Save"))) }
        #expect(x?.code == .accessibilityNotGranted && x?.hint?.contains("tells its place") == true)
        #expect(began.duration(to: .now) < .seconds(1))
    }

    @Test func aPersonInControlEndsIt() async throws {
        sent.refuse = true
        #expect(await error { _ = try await run(world([window, save]), .clickElement(.init(name: "Save"))) }?.code == .personInControl)
    }

    @Test func aWaitThatFailsEndsTheRest() async throws {
        let w = world([window, save])
        let x = await error { _ = try await run(w, .key("a"), .waitFor(.init(.window, app: "Other"), ms: 60), .key("b")) }
        #expect(x?.code == .timeout && x!.message.contains("in vain for: window Other") && x!.message.contains("w1  TextEdit") && sent.steps.filter { if case .key = $0 { true } else { false } }.count == 2)
        #expect(await error { _ = try await run(w, .waitFor(.init(.element, name: "Open"), ms: 60)) }?.message.contains("There are: Button \"Save\"") == true)
        // A screen that never rests is told, and the rest is done.
        w.pictures = (0..<200).map { UInt8($0 % 2 * 200) }
        let r = try await run(w, .waitFor(.init(.still), ms: 100), .key("c"))
        #expect(r.steps?[0].still == false && r.lines[0].contains("still moving"))
    }

    private func openMenu(_ states: [String] = []) -> World {
        let w = world([window, e(0, "Menu", at: (100, 100, 200, 100)), e(1, "MenuItem", "Wrap", states: states, at: (100, 110, 200, 20))])
        w.windows!.insert(WindowInfo(id: "w2", app: edit, frame: Rect(x: 100, y: 100, width: 200, height: 100), layer: 101), at: 0)
        return w
    }

    /// A click on the next menu was lost with the one that was still closing.
    @Test(arguments: [true, false]) func afterAChoiceTheMenuClosesFirst(_ told: Bool) async throws {
        let w = openMenu()
        async let r = run(w, .clickElement(.init(name: "Wrap")), .key("a"))
        while clicks.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(150))
        #expect(keys == 0)
        // Panels of the system don't tell it; then the end of the window counts.
        if told { w.events.append(GuestEvent(.menuClosed, source: .ax)) } else { w.windows!.removeFirst() }
        _ = try await r
        #expect(keys == 2 && clicks.count == 1)
    }

    @Test func aMenuThatStaysHoldsNothingUp() async throws {
        let began = ContinuousClock.now
        // More inside, only a move of the mouse, and an item that lies in the window itself, as on a page. Waited for, each would take five minutes.
        _ = try await run(openMenu(["submenu"]), menuLimit: 300, .clickElement(.init(name: "Wrap")), .key("a"))
        _ = try await run(openMenu(), menuLimit: 300, .moveTo(.init(name: "Wrap")), .key("a"))
        _ = try await run(world([window, e(1, "MenuItem", "Wrap")]), menuLimit: 300, .clickElement(.init(name: "Wrap")), .key("a"))
        #expect(keys == 6 && began.duration(to: .now) < .seconds(60))
    }

    @Test func whatTheActionCausedAtOnceCounts() async throws {
        let w = world([]), sent = sent
        let r = try await InputRun(plan: InputPlan(width: 1280, height: 800, naturalScrolling: true), source: w, send: { s in
            sent.steps += s; w.events.append(GuestEvent(.menuOpened, source: .ax))
        }, interval: 0.02).run([.click(x: 1, y: 1), .waitFor(.init(.event, event: .menuOpened), ms: 200)])
        #expect(r.steps?[0].found?.event != nil)
        // But not what an earlier one did.
        #expect(await error { _ = try await run(w, .key("a"), .waitFor(.init(.event, event: .menuOpened), ms: 60)) }?.code == .timeout)
    }

    @Test func badActionsDoNothingAtAll() async throws {
        for bad in [InputAction.clickElement(.init()), .clickElement(.init(scope: .screen)), .clickElement(.init(name: "a"), count: 9), .clickElement(.init(name: "a"), ms: 60_001), .waitFor(.init(.window)), .waitFor(.init(.still), ms: -1), .moveTo(.init())] {
            #expect(await error { _ = try await run(world([window, save]), .key("a"), bad) }?.code == .badRequest, "\(bad)")
        }
        #expect(sent.steps.isEmpty)
    }
}
