import Testing
import ViyProtocol
@testable import ViyGuestCore

@Suite struct WindowTrackerTests {
    private let app = AppInfo(pid: 5, name: "TextEdit")
    private func w(_ n: Int, _ x: Double = 0, _ y: Double = 0, _ width: Double = 100) -> WindowInfo {
        WindowInfo(id: "w\(n)", app: app, frame: Rect(x: x, y: y, width: width, height: 50), layer: 0)
    }

    /// Plays a sequence of (time, windows) and lists "time type id".
    private func play(_ steps: [(Double, [WindowInfo])], alive: Set<String> = [], unknown: Bool = false) -> [(event: GuestEvent, text: String)] {
        var t = WindowTracker()
        return steps.flatMap { time, list in
            t.update(list, at: time, source: .sls) { unknown ? .unknown : alive.contains($0) ? .yes : .no }.map { ($0, "\(time) \($0.type.rawValue) \($0.window!.id)") }
        }
    }

    @Test func startIsNotNews() { #expect(play([(0, [w(1), w(2)]), (1, [w(1), w(2)])]).isEmpty) }

    @Test func openAndClose() {
        let got = play([(0, []), (1, [w(1)]), (1.2, [w(1)]), (2, []), (2.05, []), (2.1, []), (3, [])])
        #expect(got.map(\.text) == ["1.2 window.opened w1", "2.1 window.closed w1"])
        #expect(got.last?.event.confirmed == true && got.last?.event.window == w(1))
    }

    @Test func anOpeningAnimationIsOneEvent() {
        let grow = (0..<6).map { (1 + Double($0) * 0.05, [w(1, 0, 0, 50 + Double($0) * 10)]) }
        let got = play([(0, [])] + grow + [(1.41, [w(1)]), (2, [w(1)])])
        #expect(got.map(\.text) == ["1.41 window.opened w1"] && got[0].event.window == w(1))
        // One that never rests is told after a second; the rest is a resize.
        let restless = (0..<30).map { (1 + Double($0) * 0.05, [w(1, 0, 0, 50 + Double($0) * 10)]) }
        #expect(play([(0, [])] + restless + [(3, [w(1, 0, 0, 340)])]).map(\.event.type) == [.windowOpened, .windowResized])
    }

    @Test func aShortLivedWindowIsStillTold() {
        #expect(play([(0, []), (1, [w(1)]), (1.05, []), (1.2, [])]).map(\.event.type) == [.windowOpened, .windowClosed])
    }

    @Test func hiddenThenShownThenHiddenThenGone() {
        #expect(play([(0, [w(1)]), (1, []), (1.1, []), (2, []), (3, [w(1)])], alive: ["w1"]).map(\.text) == ["1.1 window.hidden w1", "3.0 window.shown w1"])
        var t = WindowTracker()
        _ = t.update([w(1)], at: 0, source: .diff) { _ in .yes }
        _ = t.update([], at: 1, source: .diff) { _ in .yes }
        #expect(t.update([], at: 1.2, source: .diff) { _ in .yes }.map(\.type) == [.windowHidden])
        #expect(t.update([], at: 2, source: .diff) { _ in .no }.map(\.type) == [.windowClosed])
        #expect(t.deadline == nil)
    }

    @Test func aWindowThatItsApplicationGaveUpIsClosedThoughItLives() {
        var t = WindowTracker()
        _ = t.update([w(1), w(2)], at: 0, source: .diff) { _ in .yes }
        // On the screen nobody can give it up, and one that is not known is no news.
        #expect(t.givenUp("w1") == nil && t.givenUp("w9") == nil)
        for time in [1, 1.2] { _ = t.update([w(2)], at: time, source: .diff) { _ in .yes } }
        let e = t.givenUp("w1")
        #expect(e?.type == .windowClosed && e?.window == w(1) && e?.confirmed == true)
        #expect(t.givenUp("w1") == nil)
        // Told once, also when it goes in the end; and one that comes back is a new one.
        #expect(t.update([w(2)], at: 2, source: .diff) { _ in .no }.isEmpty)
        _ = t.update([w(1), w(2)], at: 3, source: .diff) { _ in .yes }
        #expect(t.update([w(1), w(2)], at: 3.2, source: .diff) { _ in .yes }.map(\.type) == [.windowOpened])
    }

    @Test func aBlinkIsNothing() { #expect(play([(0, [w(1)]), (1, []), (1.05, [w(1)]), (2, [w(1)])]).isEmpty) }

    @Test func unprovenCloseSaysSo() {
        let got = play([(0, [w(1)]), (1, []), (1.2, [])], unknown: true)
        #expect(got.map(\.event.type) == [.windowClosed] && got[0].event.confirmed == false)
    }

    @Test func aDragIsOneMove() {
        let drag = (0..<20).map { (1 + Double($0) * 0.05, [w(1, Double($0) * 10, 5)]) }
        let got = play([(0, [w(1)])] + drag + [(2.0, [w(1, 190, 5)]), (2.2, [w(1, 190, 5)]), (3, [w(1, 190, 5)])])
        #expect(got.map(\.text) == ["2.2 window.moved w1"])
        #expect(got[0].event.from == w(1).frame && got[0].event.window?.frame == w(1, 190, 5).frame)
    }

    @Test func resizeWinsOverMoveAndNoChangeIsSilent() {
        #expect(play([(0, [w(1)]), (1, [w(1, 5, 5, 200)]), (1.2, [w(1, 5, 5, 200)])]).map(\.event.type) == [.windowResized])
        #expect(play([(0, [w(1)]), (1, [w(1, 5)]), (1.1, [w(1)]), (1.3, [w(1)])]).isEmpty)
    }

    @Test func movementIsToldBeforeTheClose() {
        #expect(play([(0, [w(1)]), (1, [w(1, 50)]), (1.05, []), (1.2, [])]).map(\.event.type) == [.windowMoved, .windowClosed])
    }

    @Test func deadlinesAskForTheNextLook() {
        var t = WindowTracker()
        _ = t.update([w(1), w(2)], at: 0, source: .sls) { _ in .no }
        #expect(t.deadline == nil)
        _ = t.update([w(1, 9)], at: 1, source: .sls) { _ in .no }
        #expect(abs(t.deadline! - 1.1) < 0.001)
        _ = t.update([w(1, 9)], at: 1.1, source: .sls) { _ in .no }
        #expect(abs(t.deadline! - 1.15) < 0.001)
    }
}

@Suite struct ConsoleTests {
    @Test func readsTheUserAtTheScreen() {
        let user: [String: Any] = ["kCGSSessionOnConsoleKey": true, "kCGSSessionUserNameKey": "admin", "kCGSSessionUserIDKey": 501, "kCGSessionLoginDoneKey": true]
        #expect(ConsoleSession.parse([user]) == ConsoleSession(user: "admin", uid: 501, locked: false))
        #expect(ConsoleSession.parse([user.merging(["CGSSessionScreenIsLocked": true, "kCGSSessionSecureInputPID": 161]) { $1 }])
            == ConsoleSession(user: "admin", uid: 501, locked: true, secureInputPID: 161))
    }
    /// A picture is due only when somebody could see it.
    @Test func whoDrawsKnowsWhenNobodySeesIt() {
        let here = ConsoleSession(user: "admin", uid: 501, locked: false), locked = ConsoleSession(user: "admin", uid: 501, locked: true)
        #expect(ConsoleSession.unseen(here, uid: 501, displayOff: false) == nil)
        #expect(ConsoleSession.unseen(here, uid: 501, displayOff: true) != nil && ConsoleSession.unseen(locked, uid: 501, displayOff: false) != nil)
        #expect(ConsoleSession.unseen(here, uid: 502, displayOff: false) != nil && ConsoleSession.unseen(nil, uid: 501, displayOff: false) != nil)
    }
    @Test func loginWindowIsNobody() throws {
        #expect(ConsoleSession.parse([]) == nil)
        // Nobody is one thing, and not being told another.
        #expect(try ConsoleSession.told([]) == nil )
        #expect(try ConsoleSession.told([["kCGSSessionOnConsoleKey": true, "kCGSSessionUserNameKey": "_windowserver", "kCGSSessionUserIDKey": 88, "kCGSessionLoginDoneKey": false]]) == nil)
        for odd: Any? in [nil, "text", [["kCGSSessionOnConsoleKey": true, "kCGSessionLoginDoneKey": true]]] { #expect(throws: ViyError.self) { try ConsoleSession.told(odd) } }
        #expect(ConsoleSession.parse([["kCGSSessionOnConsoleKey": true, "kCGSSessionUserNameKey": "_windowserver", "kCGSSessionUserIDKey": 88, "kCGSessionLoginDoneKey": false]]) == nil)
        #expect(ConsoleSession.parse([["kCGSSessionOnConsoleKey": false, "kCGSSessionUserNameKey": "x", "kCGSSessionUserIDKey": 501]]) == nil)
    }
}
