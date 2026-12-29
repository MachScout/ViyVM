import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

@Suite @MainActor struct CommandWaitTests {
    private typealias World = WaitTests.World
    private func error(_ body: () async throws -> Void) async -> ViyError? { do { try await body(); return nil } catch { return error as? ViyError } }
    private func input(_ w: World, _ a: InputAction...) async throws -> InputResult {
        try await InputRun(plan: InputPlan(width: 1280, height: 800, naturalScrolling: true), source: w, send: { _ in }, interval: 0.02).run(a)
    }

    @Test func itsEndAndItsTextAreWaitedFor() async throws {
        let w = World(); w.commands["c1"] = CommandState(id: "c1", running: true, seconds: 1, output: "starting\n")
        #expect(try await !w.wait(.init(.command, id: "c1")).satisfied)
        #expect(try await w.wait(.init(.command, id: "c1", text: "start"), timeout: 0).satisfied)
        Task { try await Task.sleep(for: .milliseconds(150)); w.commands["c1"] = CommandState(id: "c1", running: false, seconds: 2, status: 3, output: "starting\nbad\n") }
        // An exit code that is not 0 is an answer too.
        let r = try await w.wait(.init(.command, id: "c1"), timeout: 5)
        #expect(r.satisfied && r.found[0].command?.status == 3 && r.found[0].command?.output == "starting\nbad\n")
    }

    @Test func whatCanNotComeAnyMoreIsAnErrorAtOnce() async throws {
        let w = World(); w.commands["c1"] = CommandState(id: "c1", running: false, seconds: 2, status: 1, output: "make: *** Error 1\n")
        let began = ContinuousClock.now
        let x = await error { _ = try await w.wait(.init(.command, id: "c1", text: "Listening"), timeout: 5) }
        #expect(x?.code == .commandEnded && x!.message.contains("exit code 1") && x!.message.contains("make: *** Error 1"))
        #expect(await error { _ = try await w.wait(.init(.command, id: "c7"), timeout: 5) }?.code == .commandNotFound)
        // Also behind something that is not so yet, but not when another condition is enough.
        #expect(await error { _ = try await w.wait(.init(.window, app: "Nope"), .init(.command, id: "c1", text: "Listening"), timeout: 5) }?.code == .commandEnded)
        #expect(began.duration(to: .now) < .seconds(4))
        #expect(try await w.wait(.init(.command, id: "c1", text: "Listening"), .init(.app, app: "Finder"), mode: .any, timeout: 0).found.map(\.condition) == [1])
    }

    @Test func onlyACommandMayTakeMinutes() async throws {
        let w = World(); w.commands["c1"] = CommandState(id: "c1", running: false, seconds: 2, status: 0)
        #expect(try await w.wait(.init(.command, id: "c1"), timeout: 600).satisfied)
        #expect(await error { _ = try await w.wait(.init(.command, id: "c1"), timeout: 601) }?.code == .badRequest)
        #expect(await error { _ = try await w.wait(.init(.app, app: "Finder"), timeout: 61) }?.code == .badRequest)
    }

    @Test func anActionTellsTheEndOfTheOutput() async throws {
        let w = World(); w.commands["c1"] = CommandState(id: "c1", running: false, seconds: 2, status: 0, output: "a\nb\n", errors: "warning\n")
        #expect(try await input(w, .waitFor(.init(.command, id: "c1"))).lines[0].hasSuffix("c1 ended after 2.0 s with exit code 0; the end of its output:\na\nb\nerrors: warning"))
        w.commands["c1"] = CommandState(id: "c1", running: true, seconds: 2, output: "compiling\n")
        let x = await error { _ = try await input(w, .waitFor(.init(.command, id: "c1", text: "done"), ms: 60)) }
        #expect(x?.code == .timeout && x!.message.contains("command c1 to write \"done\"") && x!.message.contains("c1 runs since 2.0 s; the end of its output:\ncompiling"))
    }

    @Test func requestsAreChecked() throws {
        let new = Hello(role: .root, version: "2", capabilities: [.exec, .background, .asRoot]), old = Hello(role: .root, version: "1", capabilities: [.exec])
        let begin = try CommandMethods.plan(ExecRequest(shell: "ls", background: true), new)
        #expect(begin.0 == "exec.start")
        let look = try CommandMethods.plan(ExecRequest(id: "c1", stop: true), new), r: CommandRequest = try look.1.decode()
        #expect(look.0 == "exec.look" && r.id == "c1" && r.stop == true)
        let plain = try CommandMethods.plan(ExecRequest(shell: "ls", timeout: 9999), old)
        #expect(plain.0 == "exec.run" && plain.2 == 608)
        for r in [ExecRequest(shell: "ls", background: true), ExecRequest(id: "c1"), ExecRequest(shell: "ls", root: true)] { #expect { try CommandMethods.plan(r, old) } throws: { ($0 as? ViyError)?.code == .toolsOutdated } }
        #expect(try (CommandMethods.plan(ExecRequest(shell: "ls", background: true, root: true), new).1.decode() as ExecRequest).root == true)
        for r in [ExecRequest(id: "c1", root: true), ExecRequest(), ExecRequest(command: ["/bin/ls"], shell: "ls"), ExecRequest(shell: "ls", stop: true), ExecRequest(shell: "ls", id: "c1"), ExecRequest(background: true, id: "c1"), ExecRequest(shell: "ls", timeout: 0, background: true)] {
            #expect { try CommandMethods.plan(r, new) } throws: { ($0 as? ViyError)?.code == .badRequest }
        }
    }
}
