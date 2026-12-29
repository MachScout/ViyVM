import AppKit
import Testing
import ViyProtocol
@testable import ViyRunner

@Suite struct InputPlanTests {
    let plan = InputPlan(width: 1280, height: 800, naturalScrolling: true)
    let shift = NSEvent.ModifierFlags.shift.rawValue | 0x2, cmd = NSEvent.ModifierFlags.command.rawValue | 0x8

    private func keys(_ actions: [InputAction]) throws -> [InputStep] {
        try plan.steps(actions).filter { if case .pause = $0 { false } else { true } }
    }

    @Test func textBehindAShortcutWaits() throws {
        let plan = InputPlan(width: 100, height: 100, naturalScrolling: true), pause = InputStep.pause(ms: InputPlan.afterShortcut)
        #expect(try plan.steps([.key("cmd+a"), .type("x")]).contains(pause))
        #expect(try !plan.steps([.key("return"), .type("x"), .key("cmd+a")]).contains(pause))
    }

    @Test func everyUSCharacterHasItsOwnKey() throws {
        let all = (32...126).map { Character(UnicodeScalar($0)) } + ["\n", "\t"]
        #expect(all.filter { Keymap.characters[$0] == nil } == [])
        let used = all.map { "\(Keymap.characters[$0]!)" }
        #expect(Set(used).count == all.count)
    }

    @Test func shiftIsHeldAroundACapital() throws {
        #expect(try keys([.type("aB")]) == [
            .key(code: 0, down: true, flags: 0), .key(code: 0, down: false, flags: 0),
            .modifier(code: 56, flags: shift), .key(code: 11, down: true, flags: shift), .key(code: 11, down: false, flags: shift), .modifier(code: 56, flags: 0),
        ])
    }

    @Test func shortcutsReleaseInReverse() throws {
        #expect(try keys([.key("cmd+shift+4")]) == [
            .modifier(code: 55, flags: cmd), .modifier(code: 56, flags: cmd | shift), .key(code: 21, down: true, flags: cmd | shift),
            .key(code: 21, down: false, flags: cmd | shift), .modifier(code: 56, flags: cmd), .modifier(code: 55, flags: 0),
        ])
        #expect(try keys([.key("cmd++")]) == keys([.key("cmd+shift+=")]))
        #expect(try keys([.key("Return")]).count == 2)
    }

    @Test func unknownCharacterTypesNothing() {
        #expect { try plan.steps([.click(x: 1, y: 1), .type("abcé")]) } throws: {
            let e = $0 as? ViyError; return e?.code == .unmappedCharacter && e!.message.contains("é") && !e!.message.contains("abc")
        }
    }

    @Test(arguments: [
        InputAction.click(x: 1280, y: 0), .click(x: -1, y: 0), .move(x: .nan, y: 1), .drag(x: 1, y: 1, toX: 1, toY: 800), .click(x: 1, y: 1, count: 4),
        .click(x: 1, y: 1, modifiers: ["hyper"]), .key("cmd+"), .key(""), .key("foo"), .key("cmd+ab"), .scroll(x: 1, y: 1, direction: .down, amount: 0), .wait(ms: 60_000),
    ]) func badActionsAreRefused(action: InputAction) {
        #expect { try plan.steps([action]) } throws: { ($0 as? ViyError)?.code == .badRequest }
    }

    @Test func doubleClickCountsUp() throws {
        let clicks = try plan.steps([.click(x: 5, y: 6, count: 2)]).compactMap { if case .mouse(.down, _, _, let n, _) = $0 { n } else { nil } }
        #expect(clicks == [1, 2])
    }

    @Test func dragEndsAtTheTarget() throws {
        let steps = try keys([.drag(x: 0, y: 0, toX: 240, toY: 120)])
        #expect(steps.last == .mouse(.up(.left), x: 240, y: 120, clicks: 1, flags: 0))
        #expect(steps.dropLast().last == .mouse(.dragged, x: 240, y: 120, clicks: 1, flags: 0))
    }

    @Test(arguments: [(-1, [-1]), (23, [10, 10, 3]), (-40, [-10, -10, -10, -10]), (0, [])] as [(Int, [Int32])]) func theWheelGoesTheWholeWay(_ pixels: Int, _ turns: [Int32]) {
        func down(_ natural: Bool) -> [Int32] {
            InputPlan(width: 100, height: 100, naturalScrolling: natural).wheel(5, 6, down: pixels).compactMap { if case .scroll(5, 6, 0, let dy) = $0 { dy } else { nil } }
        }
        #expect(down(true) == turns && down(false) == turns.map { -$0 })
    }

    @Test func scrollSignFollowsTheGuestSetting() throws {
        func dy(_ natural: Bool, _ d: InputAction.Direction) throws -> Int32 {
            try InputPlan(width: 100, height: 100, naturalScrolling: natural).steps([.scroll(x: 1, y: 1, direction: d, amount: 1)])
                .compactMap { if case .scroll(_, _, _, let dy) = $0 { dy } else { nil } }.first!
        }
        #expect(try dy(true, .down) > 0 && dy(true, .up) < 0 && dy(false, .down) < 0 && dy(false, .up) > 0)
    }

    @Test @MainActor func queueKeepsOrderAndSurvivesFailure() async throws {
        let queue = ActionQueue()
        @MainActor final class Log { var items: [Int] = [] }
        let log = Log()
        async let a: Void = queue.run { try await Task.sleep(for: .milliseconds(30)); log.items.append(1); throw CancellationError() }
        try await Task.sleep(for: .milliseconds(5))
        async let b: Void = queue.run { log.items.append(2) }
        try? await a; try await b
        #expect(log.items == [1, 2])
    }
}
