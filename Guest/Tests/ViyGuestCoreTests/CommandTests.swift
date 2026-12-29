import Foundation
import Testing
import ViyProtocol
@testable import ViyGuestCore

@Suite struct CommandRunnerTests {
    private func sh(_ line: String, _ timeout: Double = 20) throws -> ExecResult { try CommandRunner.run(["/bin/sh", "-c", line], timeout: timeout) }

    @Test func outputErrorsAndStatus() throws {
        #expect(try sh("echo out; echo err >&2; exit 3") == ExecResult(status: 3, output: "out\n", errors: "err\n"))
        #expect(try sh("kill -9 $$").status == 137)
        #expect(throws: (any Error).self) { try CommandRunner.run(["/no/such"], timeout: 1) }
    }

    @Test func longOutputIsCutAndDoesNotBlock() throws {
        let r = try sh("head -c 3000000 /dev/zero | tr '\\0' x; head -c 1048576 /dev/zero | tr '\\0' y >&2")
        #expect(r.status == 0 && r.truncated && r.output.utf8.count == 1 << 20 && r.errors.utf8.count == 1 << 20)
        // Even the worst output fits into one answer.
        let worst = ExecResult(status: 0, output: String(repeating: "\u{1}", count: 1 << 20), errors: String(repeating: "\u{1}", count: 1 << 20))
        #expect(throws: Never.self) { try Message.response(Response(id: 1, result: JSONValue(encoding: worst))).frame().encoded() }
    }

    @Test func theTimeLimitEndsChildrenToo() throws {
        let began = Date(), r = try sh("trap '' TERM; echo $$; /bin/sh -c 'trap \"\" TERM; echo $$; while :; do sleep 0.2; done' & wait; while :; do sleep 0.2; done", 0.5)
        #expect(r.timedOut && Date().timeIntervalSince(began) < 6)
        let pids = r.output.split(separator: "\n").compactMap { Int32($0) }
        #expect(pids.count == 2)
        usleep(300_000)
        for p in pids { #expect(kill(p, 0) == -1, "\(p) lives") }
    }

    @Test func aLineForTheShellMeansWhatItSays() throws {
        func line(_ s: String) throws -> ExecResult { try CommandRunner.run(CommandRunner.shell(s), timeout: 20) }
        #expect(try line("pwd").output == NSHomeDirectory() + "\n")
        // zsh has a builtin of this name, which knows nothing of `show`.
        #expect(try line("log help 2>&1; whence -p log; whence log").output.hasSuffix("/usr/bin/log\n/usr/bin/log\n"))
        #expect(try line("echo http://a.com/?b=1 /no/such*").output == "http://a.com/?b=1 /no/such*\n")
        // A pattern that fits something is still one, and so is a quoted one not.
        #expect(try line("echo /et[c]/host?; echo '/et[c]/host?'; exit 4") == ExecResult(status: 4, output: "/etc/hosts\n/et[c]/host?\n", errors: ""))
    }

    @Test func aProgramLeftInTheBackgroundDoesNotHoldTheAnswer() throws {
        let began = Date(), r = try sh("sleep 5 & echo done")
        #expect(r.output == "done\n" && !r.timedOut && Date().timeIntervalSince(began) < 4)
    }
}

@Suite struct PackageCheckTests {
    @Test func onlyOurTeamIsAccepted() {
        let safari = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        #expect(throws: ViyError.self) { try PackageCheck.verify(safari, team: "ABCDE12345") }
        // Without a team of its own the daemon can't check anything, so it takes nothing.
        for team in [nil, "", "x\" or anchor apple"] { #expect { try PackageCheck.verify(safari, team: team) } throws: { ($0 as? ViyError)?.code == .toolsOutdated } }
        #expect(throws: ViyError.self) { try PackageCheck.verify(URL(fileURLWithPath: "/no/such.app"), team: "ABCDE12345") }
    }
}
