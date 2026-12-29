import Foundation
import Testing
import ViyProtocol
@testable import ViyTest

@Suite struct CommandTests {
    /// Each command takes the next answer; the last one stays.
    private final class Shell: ViyTest.Runner, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [ExecResult], _asked: [(String, JSONValue)] = []
        var asked: [(String, JSONValue)] { lock.withLock { _asked } }
        init(_ answers: ExecResult...) { self.answers = answers }
        func call(_ method: String, _ params: JSONValue, timeout: Double) async throws -> (result: JSONValue, data: Data?) {
            try lock.withLock {
                _asked.append((method, params))
                guard method.hasPrefix("vm.exec") else { return (try method == "vm.events" ? JSONValue(encoding: EventsPage(events: [], cursor: "r-1", remaining: 0)) : .object([:]), nil) }
                return (try JSONValue(encoding: answers.count > 1 ? answers.removeFirst() : answers[0]), nil)
            }
        }
        var vm: VM { VM(name: "test-x", image: "img", os: .v(15), runner: self, interval: 0.005, grace: 0.02) }
    }

    @Test func aCommandIsRepeatedUntilItIsSo() async throws {
        let s = Shell(ExecResult(status: 1, output: "", errors: "none"), ExecResult(status: 0, output: "Hel", errors: ""), ExecResult(status: 0, output: "Hello there", errors: ""))
        try await s.vm.expect(run: "cat a", output: "Hello")
        // It is a look and no action: events before it still count.
        #expect(s.asked.map(\.0) == ["vm.exec", "vm.exec", "vm.exec"] && s.asked[0].1["shell"]?.string == "cat a")
        try await Shell(ExecResult(status: 1, output: "", errors: "")).vm.expect(run: "test -e a", status: 1)
    }

    /// By a method of its own: a runner of before that knows no root says so then, and does not run it as the user.
    @Test func rootIsAskedForByName() async throws {
        let s = Shell(ExecResult(status: 0, output: "root", errors: ""))
        #expect(try await s.vm.run("whoami", asRoot: true).output == "root")
        try await s.vm.run(program: "/bin/rm", ["-f", "/Library/a"], asRoot: true, timeout: 5)
        try await s.vm.run("whoami")
        let ran = s.asked.filter { $0.0.hasPrefix("vm.exec") }
        #expect(ran.map(\.0) == ["vm.exec_root", "vm.exec_root", "vm.exec"] && ran.map { $0.1["root"]?.bool } == [true, true, nil])
        let second: ExecRequest = try ran[1].1.decode()
        #expect(second.command == ["/bin/rm", "-f", "/Library/a"] && second.timeout == 5)
    }

    @Test func aFailureTellsWhatItWrote() async {
        let text = await message { try await Shell(ExecResult(status: 2, output: "Bye\n", errors: "no such file")).vm.expect(run: "cat a", output: "Hello", within: 0.02) }
        for part in ["cat a", "\"Hello\"", "ended with 2", "Bye", "no such file"] { #expect(text.contains(part), "\(text)") }
    }

    @Test func aTextIsPastedWhereTheFocusIs() async throws {
        let s = Shell(ExecResult(status: 0, output: "", errors: ""))
        try await s.vm.paste("Grüße")
        #expect(try s.asked.last?.1["actions"]?.decode([InputAction].self) == [.paste("Grüße")])
    }
}
