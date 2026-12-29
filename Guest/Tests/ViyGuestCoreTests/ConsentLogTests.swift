import Foundation
import Testing
import ViyProtocol
@testable import ViyGuestCore

/// Lines as `log show` wrote them on 14.6.1 and 27.3.1, without what does not matter.
@Suite struct ConsentLogTests {
    private func line(_ tccd: Int, _ what: String, _ id: String, _ rest: String) -> String { "2026-12-29 12:22:34.597 Df tccd[\(tccd):936] [com.apple.TCC:access] AUTHREQ_\(what): msgID=\(id), \(rest)" }
    private func asks(_ tccd: Int, _ id: String, _ pid: Int, _ what: String = "DesktopFolder", preflight: String = "no") -> String {
        line(tccd, "CTX", id, "function=TCCAccessRequest, service=kTCCServiceSystemPolicy\(what), preflight=\(preflight), query=1, client_dict=(null), daemon_dict=<private>") + "\n"
            + line(tccd, "ATTRIBUTION", id, "attribution={responsible={TCCDProcess: identifier=com.machscout.viyvm.guest-daemon, pid=295, auid=0, euid=0, responsible_path=/usr/local/libexec/viy-guest-daemon, binary_path=/usr/local/libexec/viy-guest-daemon}, accessing={TCCDProcess: identifier=com.apple.ls, pid=\(pid), auid=501, euid=501, binary_path=/bin/ls}, requesting={TCCDProcess: identifier=com.apple.sandboxd, pid=155, auid=0, euid=0, binary_path=/usr/libexec/sandboxd}, },") + "\n"
    }
    private func answers(_ tccd: Int, _ id: String, _ value: Int = 2) -> String { line(tccd, "RESULT", id, "authValue=\(value), authReason=4, authVersion=1, error=(null),") + "\n" }

    private func waits(_ log: String, _ pids: Set<Int32>) -> Bool { let w = ConsentLog.waiting(log, pids); return !w.asked.isEmpty || !w.silent.isEmpty }

    @Test func onlyWhoHasNoAnswerWaits() {
        // The one of the system answers, and the one of the user asks on the screen.
        let log = asks(161, "155.36", 631) + answers(161, "155.36") + asks(378, "155.37", 631) + line(378, "PROMPTING", "155.37", "service=kTCCServiceSystemPolicyDesktopFolder, subject=Sub:{/usr/local/libexec/viy-guest-daemon}")
        #expect(waits(log, [630, 631]))
        // A check that has no answer yet is no question.
        #expect(!waits(asks(378, "155.37", 631), [631]))
        // Neither another command nor the daemon that is responsible.
        #expect(!waits(log, [700]) && !waits(log, [295]) && !waits(log, [155]))
        #expect(!waits(log + "\n" + answers(378, "155.37"), [631]))
        // The answer of the other tccd has the same number by chance.
        #expect(waits(log + "\n" + answers(161, "155.37"), [631]))
    }

    /// Seen on 13.6, 14.6.1 and 27.3.1: a copy of Documents waited for hours behind the question that an earlier copy had left.
    @Test func whoWaitsBehindAnOpenQuestionWaitsToo() {
        let no = asks(136, "129.42", 1048, "AllFiles", preflight: "yes") + answers(136, "129.42", 0)
        #expect(waits(no, [1047, 1048]) && !waits(no, [1047]))
        // Refused, as with the database of permissions.
        #expect(!waits(no + "2026-12-29 14:08:27.334 E  kernel[0:4043] (Sandbox) System Policy: zsh(1048) deny(1) file-read-data /Library/Application Support/com.apple.TCC/TCC.db", [1048]))
        #expect(waits(no + "2026-12-29 14:08:27.334 E  kernel[0:4043] (Sandbox) System Policy: zsh(1515) deny(1) file-read-data /Library/Application Support/com.apple.TCC/TCC.db", [1048]))
        // Seen on 27.3.1: what only Full Disk Access opens.
        #expect(!waits(asks(136, "129.42", 1048, "AllFiles") + answers(136, "129.42", 0), [1048]))
        // It has Full Disk Access, or the folder was allowed before.
        #expect(!waits(asks(136, "129.42", 1048, "AllFiles", preflight: "yes") + answers(136, "129.42"), [1048]))
        #expect(!waits(no + asks(345, "129.43", 1048) + answers(345, "129.43"), [1048]))
        #expect(!waits(no + asks(345, "129.43", 1048) + answers(345, "129.43", 0), [1048]))
    }

    @Test func whatIsNotUnderstoodEndsNothing() {
        #expect(!waits("", [1]) && !waits("Timestamp Ty Process[PID:TID]\nAUTHREQ_ATTRIBUTION: msgID=1.1, accessing=<private>", [1]))
    }

    @Test func whoStandsStillGetsNoTurns() async throws {
        let c = try RunningCommand(["/bin/sleep", "20"])
        defer { c.end() }
        try await Task.sleep(for: .milliseconds(300))
        let pid = try #require(c.pids.first), n = try #require(ProcessMark.turns(pid))
        try await Task.sleep(for: .milliseconds(300))
        #expect(ProcessMark.turns(pid) == n && ProcessMark.turns(ProcessInfo.processInfo.processIdentifier) != nil && ProcessMark.turns(-1) == nil)
    }

    /// The answer may be in the part that is missing, so such a log ends nothing.
    @Test func aLogThatIsNotWholeProvesNothing() throws {
        let c = try RunningCommand(["/bin/sleep", "20"])
        defer { c.end() }
        let pid = Int(try #require(c.pids.first)), open = asks(378, "155.37", pid) + line(378, "PROMPTING", "155.37", "service=x")
        func waits(_ r: ExecResult) throws -> Bool { try CommandRunner.waits(c, back: 60) { _ in r } }
        #expect(try waits(ExecResult(status: 0, output: open, errors: "")))
        #expect(try !waits(ExecResult(status: 0, output: open, errors: "", truncated: true)))
        #expect(try !waits(ExecResult(status: 143, output: open, errors: "", timedOut: true)))
        #expect(try !waits(ExecResult(status: 64, output: open, errors: "")))
    }

    @Test func howFarBackTheLogGoes() throws {
        let c = try RunningCommand(["/bin/sleep", "20"])
        defer { c.end() }
        var last: [String] = []
        for back in [1, 60] { _ = try CommandRunner.waits(c, back: back) { last.append($0[3]); return ExecResult(status: 0, output: "", errors: "") } }
        #expect(last == ["1s", "2s"])
    }

    @Test func aCommandThatOnlyTakesLongIsNotEnded() throws {
        let r = try CommandRunner.run(["/bin/sh", "-c", "sleep 1; echo out"], timeout: 20, key: "k1")
        #expect(r.output == "out\n" && r.status == 0)
        #expect(try !CommandRunner.endWaiting("k1"))
    }
}
