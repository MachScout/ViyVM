import Foundation
import Synchronization
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

/// Looks at a made-up screen five times a second, as the runner does.
private struct Screening {
    var watch = PictureWatch(), now = 0.0
    var steps: [(at: Double, step: PictureWatch.Step)] = []
    var questions: [Double] { steps.filter { $0.step == .ask }.map(\.at) }
    /// All but the questions.
    var told: [PictureWatch.Step] { steps.map(\.step).filter { $0 != .ask } }
    /// Pictures so far; nil when there is none on the screen.
    var picture: Int? = 1

    /// `each`: seconds between two pictures. A guest that draws gives one more, unless `stuck`.
    mutating func go(_ seconds: Double, each: Double? = nil, _ answer: PictureWatch.Answer = .unknown, stuck: Bool = false, mayAsk: Bool = true) {
        let end = now + seconds
        var next = each.map { now + $0 }
        while now < end - 0.001 {
            now += 0.2
            if let each, let n = next, now >= n - 0.01 { picture! += 1; next = n + each }
            // Two surfaces take turns, and each has a seed of its own.
            let mark = picture.map { PictureWatch.Mark(surface: UInt32($0 % 2), seed: UInt32($0 / 2)) }, step = watch.look(mark, at: now, mayAsk: mayAsk)
            guard step != .none else { continue }
            steps.append((now, step))
            guard step == .ask else { continue }
            if answer == .drawn, !stuck { picture! += 1 }
            watch.hear(answer, at: now)
        }
    }
}

private func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.5 } ?? false }

@Suite struct PictureWatchTests {
    @Test func whereTheClockRunsNobodyIsAsked() {
        var s = Screening()
        s.go(600, each: 1, .drawn, stuck: true)
        #expect(s.steps.isEmpty && s.watch.age(at: s.now) == nil)
    }

    /// An application in full screen, or a clock without seconds.
    @Test func aScreenAtRestIsNoFault() {
        var s = Screening()
        s.go(600, .drawn)
        #expect(s.told.isEmpty && (100...121).contains(s.questions.count) && near(s.questions.first, 2))
        s.go(600, each: 60, .drawn)
        #expect(s.told.isEmpty)
    }

    @Test func aPictureThatStandsStillIsToldOnceAndSoIsItsEnd() {
        var s = Screening()
        s.go(10, each: 1, .drawn, stuck: true)
        s.go(5.5, .drawn, stuck: true)
        #expect(s.told == [.stopped(silent: false)] && near(s.steps.last?.at, 15) && near(s.watch.age(at: s.now), 5.5))
        s.go(120, .drawn, stuck: true)
        #expect(s.told.count == 1 && near(s.watch.age(at: s.now), 125.5))
        s.go(3, each: 1, .drawn)
        guard case .movesAgain(let after)? = s.told.last, s.told.count == 2 else { Issue.record("\(s.steps)"); return }
        #expect(near(after, 126.5) && s.watch.age(at: s.now) == nil)
        // The next time is told again.
        s.go(20, .drawn, stuck: true)
        #expect(s.told.count == 3 && s.told.last == .stopped(silent: false))
    }

    /// Nothing moves there by itself, so nobody else would bring a new picture.
    @Test(arguments: [PictureWatch.Answer.drawn, .silent]) func theEndIsSeenOnAScreenAtRestToo(_ answer: PictureWatch.Answer) {
        var s = Screening()
        s.go(10, each: 1); s.go(60, answer, stuck: true)
        #expect(s.told.count == 1)
        s.go(6, .drawn)
        guard case .movesAgain? = s.told.last, s.told.count == 2 else { Issue.record("\(s.steps)"); return }
        s.go(60, .drawn)
        #expect(s.told.count == 2)
    }

    /// A display that is off, a locked screen, another user; and guest tools that don't know the question.
    @Test(arguments: [PictureWatch.Answer.unseen, .unknown]) func whereNobodyCanTellNothingIsSaid(_ answer: PictureWatch.Answer) {
        var s = Screening()
        s.go(10, each: 1, answer); s.go(600, answer)
        #expect(s.told.isEmpty && s.questions.count > 100)
    }

    /// As in the night when the lists of windows hung too: the clock had been running until then.
    @Test func aSilentGuestCountsWhereTheClockRan() {
        var s = Screening()
        s.go(10, each: 1, .silent); s.go(20, .silent)
        #expect(s.told == [.stopped(silent: true)])
        // Where nothing moved before, it may be at rest.
        var still = Screening()
        still.go(600, .silent)
        #expect(still.told.isEmpty)
        var slow = Screening()
        slow.go(300, each: 4, .silent)
        #expect(slow.told.isEmpty)
    }

    /// macOS gives no picture at all while its display is off, and none before it draws for the first time.
    @Test func withoutAPictureNothingIsKnown() {
        var s = Screening()
        s.picture = nil
        s.go(60, .drawn, stuck: true)
        #expect(s.steps.isEmpty)
        s.picture = 1; s.go(1.5, .drawn, stuck: true)
        #expect(s.steps.isEmpty)
        s.picture = nil; s.go(60); s.picture = 1; s.go(1.5)
        #expect(s.steps.isEmpty)
    }

    /// This Mac slept, or the runner was held up: what came meanwhile is not known, so the time begins anew.
    @Test func aGapInTheLookingProvesNothing() {
        var s = Screening()
        s.go(10, each: 1)
        s.now += 30; s.go(1.5, .drawn, stuck: true)
        #expect(s.steps.isEmpty)
        s.go(1, .drawn, stuck: true)
        #expect(s.questions.count == 1 && s.told.isEmpty)
        // Also when the picture was on its way.
        s.now += 30; s.go(2, .drawn, stuck: true)
        #expect(s.told.isEmpty)
    }

    /// While it starts, shuts down or is saved. What stood still before does so still, and its end is seen.
    @Test func aVMThatIsNotReadyIsNotAsked() {
        var s = Screening()
        s.go(10, each: 1); s.go(60, .drawn, stuck: true, mayAsk: false)
        #expect(s.steps.isEmpty)
        s.go(1.5, .drawn, stuck: true)
        #expect(s.steps.isEmpty)
        s.go(10, .drawn, stuck: true)
        #expect(s.told == [.stopped(silent: false)])
        s.go(20, .drawn, stuck: true, mayAsk: false)
        #expect(s.told.count == 1 && (s.watch.age(at: s.now) ?? 0) > 25)
        s.go(2, each: 1, mayAsk: false)
        #expect(s.told.count == 2 && s.watch.age(at: s.now) == nil)
    }

    @Test func aPictureThatCameMeanwhileIsAnAnswer() {
        var w = PictureWatch()
        func look(_ seed: UInt32, _ t: Double) -> PictureWatch.Step { w.look(.init(surface: 1, seed: seed), at: t, mayAsk: true) }
        for t in stride(from: 0.0, through: 10, by: 0.5) { _ = look(UInt32(t), t) }
        for t in [10.5, 11, 11.5] { #expect(look(10, t) == .none) }
        #expect(look(10, 12) == .ask)
        // While the question is out, nobody asks again, however long that takes.
        for t in stride(from: 12.5, through: 20, by: 0.5) { #expect(look(10, t) == .none) }
        #expect(look(11, 20.5) == .none)
        w.hear(.drawn, at: 20.6)
        for t in stride(from: 21, through: 22, by: 0.5) { #expect(look(11, t) == .none) }
        #expect(look(11, 22.5) == .ask)
    }
}

/// What the guest answers, over a real link.
@Suite @MainActor struct DrawQuestionTests {
    private func ask(_ can: [Capability] = [.drawing], within seconds: Double = 5, _ answer: @escaping @Sendable (Request) -> Response?) async throws -> PictureWatch.Answer {
        let hub = GuestHub(log: EventLog(run: "r")), (host, link) = socketPair()
        hub.serve(host)
        try link.send(.hello(Hello(role: .session, version: "1", capabilities: can)))
        Thread.detachNewThread {
            while let m = try? link.receiveMessage() { if case .request(let r) = m, let a = answer(r) { try? link.send(.response(a)) } }
        }
        #expect(await eventually { hub.parts.count == 1 })
        let session = try #require(hub.parts[.session]), a = await session.draw(within: seconds)
        await hub.hangUp()
        return a
    }

    @Test func whatTheGuestSaysIsTaken() async throws {
        #expect(try await ask { Response(id: $0.id, result: $0.method == "screen.draw" ? .object([:]) : .null) } == .drawn)
        #expect(try await ask { Response(id: $0.id, result: .object(["unseen": .string("the display is off")])) } == .unseen)
        #expect(try await ask { Response(id: $0.id, error: ViyError(.internalError, "no")) } == .unknown)
        #expect(try await ask(within: 0.2) { _ in nil } == .silent)
    }

    @Test func olderGuestToolsAreNotAsked() async throws {
        let asked = Mutex(0)
        #expect(try await ask([.windows]) { r in asked.withLock { $0 += 1 }; return Response(id: r.id, result: .object([:])) } == .unknown)
        #expect(asked.withLock { $0 } == 0)
    }
}

@Suite @MainActor struct FrozenPictureTests {
    /// Without a VM there is only the runner to look at. It is a process that does nothing here, because whoever is looked at is held up,
    /// and other tests count the time.
    @Test func whatMayTellWhyIsWrittenDown() async throws {
        let runner = Process()
        runner.executableURL = URL(filePath: "/bin/sleep"); runner.arguments = ["60"]
        try runner.run(); defer { runner.terminate() }
        let url = FileManager.default.temporaryDirectory.appending(path: "viy-frozen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let f = try FrozenPicture(VMBundle(url: url, config: VMConfig(raw: [:]), meta: VMMeta()))
        f.note("one"); f.note("two"); f.add("a.txt", Data("A".utf8))
        await f.lookHere(runner: runner.processIdentifier)
        await f.lookThere(GuestHub(log: EventLog(run: "r")))
        func text(_ name: String) throws -> String { try String(contentsOf: f.folder.appending(path: name), encoding: .utf8) }
        let about = try text("about.txt").split(separator: "\n")
        #expect(about.count == 5 && about[0].hasSuffix(" one") && about[1].hasSuffix(" two") && about[2].contains("were not found") && about[3].contains("1 processes") && about[4].contains("were not taken"), "\(about)")
        #expect(try text("runner.txt").contains("Call graph:") && text("a.txt") == "A")
        #expect(try text("processes.txt").contains("vm.swapusage") && text("processes.txt").contains("\(runner.processIdentifier) "))
        #expect(try !text("mac.log").contains("log: ") && !FileManager.default.fileExists(atPath: f.folder.appending(path: "runner.failed").path))
    }
}
