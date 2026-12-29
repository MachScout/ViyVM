import Foundation
import Synchronization
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

/// A door that stays closed until the test opens it.
@MainActor private final class Door {
    private var waiting: [CheckedContinuation<Void, Never>] = [], opened = false
    private(set) var reached = false
    func pass() async { reached = true; if !opened { await withCheckedContinuation { waiting.append($0) } } }
    func open() { opened = true; waiting.forEach { $0.resume() }; waiting = [] }
}

@Suite @MainActor struct PowerTests {
    private func code(_ job: () async throws -> Void) async -> ViyError.Code? { do { try await job(); return nil } catch { return (error as? ViyError)?.code } }
    /// A machine that notes what it is told, and takes as long for a pause as the door is closed.
    private func power(_ door: Door, _ done: @escaping (String) -> Void) -> Power {
        let p = Power()
        p.state = .guestReady
        p.machine = .init(pause: { await door.pass(); done("pause") }, resume: { done("resume") })
        return p
    }

    @Test func aStopWaitsForThePauseThatGoesOn() async throws {
        for next in [VMState.stopping, .saving] {
            var done: [String] = []
            let door = Door(), p = power(door) { done.append($0) }
            let pause = Task { try await p.pause() }
            #expect(await eventually { door.reached })
            let leave = Task { try await p.leave(for: next, goOn: true) }
            try await Task.sleep(for: .milliseconds(50))
            // The machine is being frozen: nobody may ask it to shut down now.
            #expect(p.state == .guestReady)
            door.open()
            try await pause.value
            #expect(try await leave.value == .running)
            // It went on before it was left, so what comes back after a failure runs.
            #expect(done == ["pause", "resume"] && p.state == next)
        }
    }

    @Test func aPauseNeverWritesOverAnEnd() async throws {
        let door = Door(), p = power(door) { _ in }
        let pause = Task { try await p.pause() }
        #expect(await eventually { door.reached })
        p.state = .stopped; door.open()
        #expect(await code { try await pause.value } == .vmNotRunning)
        #expect(p.state == .stopped)
        #expect(try await p.leave(for: .stopping, goOn: true) == nil && p.state == .stopped)
        p.state = .stopping
        #expect(await code { try await p.pause() } == .vmNotRunning)
    }

    @Test func aStopWaitsForASaveAndASaveNeverWritesOverAStop() async throws {
        let p = power(Door()) { _ in }
        #expect(try await p.leave(for: .saving, goOn: true) == .guestReady)
        let stop = Task { try await p.leave(for: .stopping, goOn: true) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(p.state == .saving)
        p.state = .saved
        #expect(try await stop.value == nil && p.state == .saved)
        p.state = .stopping
        #expect(await code { _ = try await p.leave(for: .saving, goOn: true) } == .vmNotRunning)
        #expect(p.state == .stopping)
    }

    @Test func switchingOffAPausedVMDoesNotLetItGoOn() async throws {
        var done: [String] = []
        let door = Door(), p = power(door) { done.append($0) }
        door.open()
        try await p.pause()
        #expect(try await p.leave(for: .stopping, goOn: false) == .paused)
        #expect(done == ["pause"])
    }

    @Test func nothingBeginsInAPausedVMThatWaitedForItsTurn() async throws {
        let q = ActionQueue(), door = Door(); var paused = false, acted = false
        q.mayBegin = { if paused { throw Paused.refusal } }
        let typing = Task { try await q.run { await door.pass() } }
        let pause = Task { try await q.run(always: true) { paused = true } }
        let act = Task { try await q.run { acted = true } }
        #expect(await eventually { door.reached })
        door.open()
        try await typing.value; try await pause.value
        do { try await act.value; Issue.record("it was done") } catch { #expect(error as? ViyError == Paused.refusal) }
        #expect(!acted)
        try await q.run(always: true) { paused = false }
        try await q.run { acted = true }
        #expect(acted)
    }

    @Test func aPauseThatWaitedIsRefusedWhenAPersonHasTakenControl() async throws {
        var done: [String] = [], control = Control()
        let q = ActionQueue(), typed = Door(), quick = Door(), p = power(quick) { done.append($0) }
        quick.open()
        let typing = Task { try await q.run { await typed.pass() } }
        #expect(await eventually { typed.reached })
        let pause = Task { try await p.pause(after: q) { if control.held { throw Control.refusal } } }
        try await Task.sleep(for: .milliseconds(20))
        control.take(); typed.open()
        try await typing.value
        #expect(await code { try await pause.value } == .personInControl)
        #expect(done.isEmpty && p.state == .guestReady)
        control.release()
        try await p.pause(after: q) { if control.held { throw Control.refusal } }
        #expect(p.state == .paused)
    }

    @Test func aClientThatWaitsIsToldAndOneThatLeftGetsNothing() async throws {
        let q = ActionQueue(), door = Door(), pings = Mutex(0), here = Mutex(true); var done = 0
        let typing = Task { try await q.run { await door.pass() } }
        #expect(await eventually { door.reached })
        try await ClientServer.$ping.withValue({ pings.withLock { $0 += 1 }; return here.withLock { $0 } }) {
            let patient = Task { try await q.runForClient(every: 0.02) { done += 1 } }
            #expect(await eventually { pings.withLock { $0 } > 2 })
            door.open()
            try await typing.value; try await patient.value
            #expect(done == 1)
            here.withLock { $0 = false }
            #expect(await code { try await q.runForClient { done += 10 } } == .timeout)
            #expect(done == 1)
        }
    }

    // MARK: Looking at the screen while things change

    private static let button = [RecognizedText(text: "Shut Down", frame: Rect(x: 610, y: 316, width: 60, height: 14)), RecognizedText(text: "Restart", frame: Rect(x: 610, y: 350, width: 60, height: 14)),
                                 RecognizedText(text: "Cancel", frame: Rect(x: 610, y: 418, width: 60, height: 14))]

    @Test func nobodyClicksAfterAStopHasGivenUp() async {
        for texts in [Self.button, []] {
            var goesOn = true, acts = 0, looks = 0
            await ShutDownClicker(inRecovery: { texts.isEmpty && looks > 5 }, goesOn: { goesOn }, viaTools: { false }, texts: { looks += 1; if looks == 5 { goesOn = false }; return looks == 5 ? texts : nil },
                                  ask: { acts += 1 }, click: { _, _ in acts += 1 }, found: { _ in acts += 1 }, pace: 0.001).run()
            #expect(acts == 0 && looks == 5)
        }
    }

    @Test func theClickerAnswersAndAsksAgain() async {
        var goesOn = true, asked = 0, clicks: [Double] = [], looks = 0
        await ShutDownClicker(inRecovery: { false }, goesOn: { goesOn }, viaTools: { false }, texts: { looks += 1; return looks < 6 ? [] : Self.button }, ask: { asked += 1 },
                              click: { x, _ in clicks.append(x); goesOn = false }, found: { #expect(!$0) }, pace: 0.001).run()
        #expect(asked == 1 && clicks == [640])
    }

    @Test func recoveryIsNotToldOfAPausedVM() async {
        var state = VMState.running, looks = 0
        let there = await RecoveryScreen.appears(runs: { state == .running }, over: { state == .stopped }, pace: 0.001) {
            looks += 1
            // Paused, then stopped, while the same text was being read once more.
            if looks == 2 { state = .paused; Task { try? await Task.sleep(for: .milliseconds(30)); state = .stopped } }
            return ["Options"]
        }
        #expect(!there && looks == 2)
        var n = 0
        #expect(await RecoveryScreen.appears(runs: { true }, over: { false }, pace: 0.001) { n += 1; return n < 3 ? ["Opt"] + (n == 2 ? ["x"] : []) : ["Options"] })
        #expect(n == 4)
    }
}
