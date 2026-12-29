import Foundation
import Testing
import ViyProtocol
@testable import ViyGuestCore

@Suite struct BackgroundTests {
    private let all = BackgroundCommands(running: 3, ended: 2)
    private func start(_ line: String, timeout: Double? = nil) throws -> String { try all.start(["/bin/sh", "-c", line], timeout: timeout).id }
    private func ended(_ id: String, text: String? = nil, tail: Int? = nil) throws -> CommandState { try until(id, text: text, tail: tail) { !$0.running } }
    private func until(_ id: String, text: String? = nil, tail: Int? = nil, _ fits: (CommandState) -> Bool) throws -> CommandState {
        let end = Date().addingTimeInterval(30)
        while true {
            let s = try all.look(.init(id: id, text: text, tail: tail))
            if fits(s) || Date() > end { return s }
            usleep(20_000)
        }
    }
    private func pids(_ s: CommandState) -> [Int32] { s.output.split(separator: "\n").compactMap { Int32($0) } }
    private func alive(_ p: [Int32]) -> [Int32] {
        for _ in 0..<50 { if p.allSatisfy({ kill($0, 0) == -1 }) { return [] }; usleep(20_000) }
        return p.filter { kill($0, 0) == 0 }
    }

    @Test func itAnswersAtOnceAndGoesOn() throws {
        let first = try all.start(["/bin/sh", "-c", "echo out; echo err >&2; read x; sleep 0.3; echo later; exit 3"], timeout: nil)
        let id = first.id
        #expect(first == CommandState(id: id, running: true, seconds: 0) && id.hasPrefix("c1-"))
        let now = try until(id) { $0.output == "out\n" }
        #expect(now.running && now.status == nil)
        let s = try ended(id)
        #expect(s.status == 3 && s.output == "out\nlater\n" && s.errors == "err\n" && !s.truncated && s.stopped == nil && s.timedOut == nil && s.seconds >= 0.2)
        #expect(try all.look(.init(id: id, tail: 3)).output == "er\n" && all.look(.init(id: id, tail: 3)).truncated)
        #expect(try start("true") == id.replacing("c1", with: "c2"))
        #expect { try all.start(["/no/such"], timeout: nil) } throws: { _ in true }
    }

    @Test func aTextIsFoundWhateverComesAfterIt() throws {
        let id = try start("sleep 0.3; printf 'Server REA'; sleep 0.2; echo 'dy'; head -c 3000000 /dev/zero | tr '\\0' x; echo; echo the end; sleep 300")
        #expect(try all.look(.init(id: id, text: "server ready")).found == false)
        let s = try until(id) { $0.output.hasSuffix("the end\n") }
        // The middle is gone, and the beginning and the end are there.
        #expect(s.truncated && s.output.hasPrefix("Server REAdy\nxxx") && s.output.contains("bytes left out") && s.output.utf8.count < CommandRunner.maxOutput + 70_000)
        #expect(try all.look(.init(id: id, text: "server ready")).found == true && all.look(.init(id: id, text: "THE END")).found == true && all.look(.init(id: id, text: "nothing")).found == false)
        for bad in ["", String(repeating: "x", count: 1001)] { #expect(throws: ViyError.self) { try all.look(.init(id: id, text: bad)) } }
        #expect(try all.look(.init(id: id, stop: true)).stopped == true)
    }

    @Test func whenItHasEndedAllOfItsTextIsThere() throws {
        for n in 0..<10 {
            let id = try start("head -c 200000 /dev/zero | tr '\\0' x; echo done\(n)")
            #expect(try ended(id, text: "done\(n)").found == true)
        }
    }

    @Test func stopEndsEverythingItStarted() throws {
        // A child, one whose parent has ended, and one that does not listen.
        let id = try start("echo $$; sleep 300 & echo $!; (sleep 301 & echo $!); sh -c 'trap \"\" TERM; echo $$; while :; do sleep 0.2; done' & wait")
        let p = pids(try until(id) { pids($0).count == 4 })
        #expect(p.count == 4 && p.allSatisfy { kill($0, 0) == 0 })
        let s = try all.look(.init(id: id, stop: true))
        #expect(!s.running && s.stopped == true && s.status == 143)
        #expect(alive(p).isEmpty)
        // Once more does no harm.
        #expect(try all.look(.init(id: id, stop: true)).status == 143)
    }

    @Test func whatAnEndedCommandLeftBehindIsStoppedToo() throws {
        let id = try start("sleep 300 & echo $!; exit 5"), s = try ended(id), p = pids(s)
        #expect(s.status == 5 && p.count == 1 && kill(p[0], 0) == 0)
        let after = try all.look(.init(id: id, stop: true))
        #expect(after.status == 5 && after.stopped == nil && alive(p).isEmpty)
    }

    @Test func theTimeLimitEndsIt() throws {
        let s = try ended(start("echo a; sleep 300", timeout: 0.3))
        #expect(s.timedOut == true && s.stopped == nil && s.output == "a\n")
    }

    @Test func onlySoManyAreKept() throws {
        let ids = try (0..<4).map { _ in try ended(start("true")).id }
        // When the fourth began, two of the ended ones were kept.
        #expect { try all.look(.init(id: ids[0])) } throws: { ($0 as? ViyError)?.code == .commandNotFound && ($0 as? ViyError)?.message.contains(ids[1...].joined(separator: ", ")) == true }
        let running = try (0..<3).map { _ in try start("sleep 300") }
        #expect { try start("true") } throws: { ($0 as? ViyError)?.message.contains(running.joined(separator: ", ")) == true }
        for r in running { _ = try all.look(.init(id: r, stop: true)) }
        #expect(throws: Never.self) { try start("true") }
    }

    @Test func theOneThatEndedFirstIsForgottenFirst() throws {
        let long = try start("sleep 0.6"), short = try (0..<2).map { _ in try ended(start("true")).id }
        _ = try ended(long)
        _ = try start("true")
        #expect(try all.look(.init(id: long)).status == 0 && all.look(.init(id: short[1])).status == 0)
        #expect(throws: ViyError.self) { try all.look(.init(id: short[0])) }
    }

    @Test func itsTimeIsThatOfItsEndAndNotOfTheLook() throws {
        // The child holds the pipe open.
        let id = try start("sleep 300 & echo $!; sleep 0.2")
        Thread.sleep(forTimeInterval: 2)
        let s = try all.look(.init(id: id))
        #expect(!s.running && s.status == 0 && s.seconds < 1.5)
        _ = try all.look(.init(id: id, stop: true))
        #expect(alive(pids(s)).isEmpty)
    }

    @Test func anIdFromBeforeARestartIsUnknown() throws {
        let old = try start("true")
        let after = BackgroundCommands(), new = try after.start(["/bin/sleep", "300"], timeout: nil).id
        #expect(old != new)
        #expect { try after.look(.init(id: old, stop: true)) } throws: { ($0 as? ViyError)?.code == .commandNotFound }
        #expect(try after.look(.init(id: new)).running && after.look(.init(id: new, stop: true)).stopped == true)
    }

    @Test func aStrangerWithTheSameNumberIsLeftAlone() throws {
        // A group of its own, as another program would have it that got the number later.
        let stranger = Process()
        stranger.executableURL = URL(filePath: "/bin/sleep"); stranger.arguments = ["300"]
        try stranger.run(); defer { stranger.terminate() }
        let pid = stranger.processIdentifier, mark = try #require(ProcessMark(pid))
        #expect(mark.group == pid && ProcessMark.members(of: pid) == [mark])
        let gone = Process(); gone.executableURL = URL(filePath: "/usr/bin/true"); try gone.run()
        let before = ProcessMark(gone.processIdentifier); gone.waitUntilExit()
        #expect(Family(known: Set([before].compactMap { $0 }), group: pid).running.isEmpty)
        #expect(Family(known: [mark], group: pid).running == [mark])
    }
}
