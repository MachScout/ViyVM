import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct UsageTests {
    private let home = Home(url: FileManager.default.temporaryDirectory.appending(path: "usage-\(UUID().uuidString)"))
    private func done() { try? FileManager.default.removeItem(at: home.url) }
    private static let start = 1_798_000_000.0

    private func call(_ at: Double, _ tool: String, _ seconds: Double = 0.1, vm: String? = "v", params: String? = nil, asked: Int = 50, text: Int = 100, pictures: [JournalSize.Picture]? = nil, _ error: ViyError? = nil) -> JournalEntry {
        JournalEntry(time: Self.start + at, seconds: seconds, client: "mcp-1", vm: vm, action: tool, params: params.map(json), error: error, size: .init(asked: asked, text: text, pictures: pictures))
    }
    private func json(_ s: String) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) }
    private func inVM(_ at: Double, _ method: String, _ seconds: Double, _ params: String, result: String? = nil, client: String = "mcp-1", _ error: ViyError? = nil) -> JournalEntry {
        JournalEntry(time: Self.start + at + 0.01, seconds: seconds - 0.02, client: client, action: method, params: json(params), result: result.map(json), error: error)
    }
    private func write(_ head: JournalHead, _ all: [JournalEntry]) { let j = Journal(head, home: home); all.forEach(j.add); j.flush() }
    private func agent(_ all: [JournalEntry], client: String = "mcp-1", began: Double = 0) { write(JournalHead(.agent, began: Self.start + began, viy: "0.2.0", client: client, program: "claude-code 2"), all) }
    private func machine(_ all: [JournalEntry], _ name: String = "v") { write(JournalHead(.vm, began: Self.start - 1, viy: "0.2.0", vm: name, image: "sequoia", os: "15.6.1"), all) }
    private func usage() throws -> Usage { Usage(try home.agentRun(), home: home) }

    // MARK: Runs

    @Test func aConversationIsCutWhereTheWorkEnded() {
        let clone = call(0, "vm_clone", vm: nil, params: #"{"source":"a","name":"v"}"#)
        func runs(_ more: [JournalEntry]) -> [Int] { AgentRun.split([clone] + more).map(\.count) }
        // While a VM is in use only a long pause cuts.
        #expect(runs([call(1500, "vm_input")]) == [2] && runs([call(2000, "vm_input")]) == [1, 1])
        // After the VM is gone two minutes do, and an agent that goes on at once with another VM is still at the same work.
        let gone = [call(10, "vm_stop"), call(11, "vm_delete"), call(11.2, "vm_list", vm: nil)]
        #expect(runs(gone + [call(200, "vm_start", vm: "w")]) == [4, 1] && runs(gone + [call(60, "vm_start", vm: "w")]) == [5])
        // One of two VMs is left; a stop that failed leaves its VM in use.
        #expect(runs([call(1, "vm_start", vm: "w")] + gone + [call(500, "vm_input", vm: "w")]) == [6])
        #expect(runs([call(10, "vm_stop", .init(.timeout, "late")), call(500, "vm_input")]) == [3])
        // A long command is no pause, and a look at the list no run.
        #expect(runs([call(1, "vm_exec", 4000), call(4100, "vm_input")]) == [3])
        #expect(AgentRun.split([call(0, "vm_list", vm: nil)]).isEmpty)
    }
    private func call(_ at: Double, _ tool: String, _ error: ViyError) -> JournalEntry { call(at, tool, 0.1, error) }

    @Test func runsAreFoundByWhatAPersonKnows() throws {
        defer { done() }
        #expect { try home.agentRun() } throws: { ($0 as? ViyError)?.message == "No agent has worked in a VM yet." }
        agent([call(0, "vm_input"), call(1, "vm_delete"), call(500, "vm_input", vm: "w")])
        agent([call(300, "vm_input", vm: "x")], client: "mcp-2", began: 299)
        machine([inVM(0, "vm.input", 0.1, "{}")])
        // The last is the one that ended last, not the one that began last.
        #expect(home.agentRuns().map(\.name) == ["mcp-1:2", "mcp-2", "mcp-1:1"])
        #expect(try home.agentRun().name == "mcp-1:2" && home.agentRun("3").name == "mcp-1:1" && home.agentRun("mcp-1:1").entries.count == 2)
        #expect(try home.agentRun("v").name == "mcp-1:1" && home.agentRun("mcp-2").vms == ["x"])
        let whole = try home.agentRun("mcp-1")
        #expect(whole.name == "mcp-1" && whole.entries.count == 3 && whole.vms == ["v", "w"])
        #expect(try home.agentRun(whole.file.url.path).entries.count == 3)
        #expect { try home.agentRun("nobody") } throws: { ($0 as? ViyError)?.hint == "Run: viy usage --list" }
        #expect { try home.agentRun(home.journals(of: "v")[0].url.path) } throws: { ($0 as? ViyError)?.hint == "Run: viy usage v" }
        #expect(home.agentRuns()[1].line(2, .gmt) == "  2  mcp-2           2026-12-23 04:31:40        0.1 s      1     195  x")
    }

    // MARK: Tokens

    @Test(arguments: [(200, 200, 64), (1000, 1000, 1296), (640, 400, 345), (1920, 1080, 2691), (2000, 1500, 3888), (3840, 2160, 4784)])
    func picturesCostWhatTheDocumentationSays(w: Int, h: Int, tokens: Int) { #expect(TokenEstimate.picture(.init(width: w, height: h)) == tokens) }

    @Test func requestsAreToldFromThePauses() {
        // Two calls at once, one right after them, and one that the model had to think about.
        #expect(TokenEstimate.requests([call(0, "a", 3), call(0.1, "b", 0.1), call(4, "c", 0.1), call(6, "d")]) == [0, 0, 0, 1])
        #expect(TokenEstimate.requests([]) == [])
    }

    /// The same pauses inside of an answer, and models that need 1 and 3 seconds for a new one.
    @Test func aFasterModelNeedsShorterPauses() {
        func run(_ thinks: Double) -> Int {
            var t = 0.0, calls: [JournalEntry] = []
            for _ in 0..<20 { calls += [call(t, "a", 0.1), call(t + 0.45, "b", 0.1)]; t += 0.55 + thinks }
            return Set(TokenEstimate.requests(calls)).count
        }
        #expect(run(1) == 20 && run(3) == 20 && run(60) == 20)
        // Hardly a pause to go by, and pauses of a person.
        #expect(TokenEstimate.pauseOfModel([0.01, 1, 1, 1]) == 1.5 && TokenEstimate.pauseOfModel(Array(repeating: 40, count: 12)) == 1.5 && TokenEstimate.pauseOfModel(Array(repeating: 0.5, count: 12)) == 0.4)
    }

    @Test func everyAnswerIsReadAgainWithEachLaterRequest() throws {
        defer { done() }
        agent([call(0, "vm_state", asked: 10, text: 1000), call(10, "vm_screenshot", asked: 20, text: 0, pictures: [.init(width: 640, height: 400)]), call(20, "vm_input", asked: 0, text: 0)])
        let u = try usage()
        // 75 + 5 and 45 + 500; 75 + 10 and 45 + 345; 75 and 45.
        #expect(u.requests == 3 && u.estimate == .init(written: 80 + 85 + 75, answers: 545 + 390 + 45, pictures: 345, readAgain: 625 * 2 + 475))
        #expect(u.largest.map(\.tokens) == [625, 475, 120] && u.largest.map(\.again) == [2, 1, 0] && u.pictures == 1)
        #expect(u.tools.map(\.name) == ["vm_state", "vm_screenshot", "vm_input"])
    }

    // MARK: Time

    @Test func timeIsToolsWaitingAndTheRest() throws {
        defer { done() }
        let input = #"{"actions":[{"action":"click","x":1,"y":2},{"action":"wait","ms":1500},{"action":"click","element":{"name":"Save"}},{"action":"wait","for":{"kind":"still"}}]}"#
        agent([call(0, "vm_input", 5), call(1, "vm_screenshot", 6), call(27, "vm_wait_for", 3), call(31, "vm_exec", 4), call(36, "vm_exec", 1)])
        machine([
            inVM(0, "vm.input", 5, input, result: #"{"steps":[{"action":3,"seconds":0.7},{"action":4,"seconds":2,"still":false}]}"#),
            // Somebody else at the same time.
            inVM(0, "vm.input", 5, #"{"actions":[{"action":"wait","ms":4000}]}"#, client: "cli-9"),
            inVM(1, "vm.screenshot", 6, "{}"), inVM(27, "vm.wait_for", 3, #"{"conditions":[{"kind":"still"}]}"#, result: #"{"satisfied":false,"seconds":3,"found":[]}"#),
            // More than the command took can't have been waited.
            inVM(31, "vm.exec", 4, #"{"shell":"make; sleep 2.5; ls"}"#), inVM(36, "vm.exec", 1, #"{"shell":"sleep 100 & ls"}"#),
        ])
        let u = try usage()
        // Two calls ran together from 1 to 5. The wait of the click for its element is the tool.
        #expect(abs(u.time.all - 37) < 0.01 && abs(u.time.waiting - (1.5 + 2 + 3 + 2.5 + 1)) < 0.01 && abs(u.time.tools - 5) < 0.01 && abs(u.time.between - 22) < 0.01)
        #expect(abs(u.time.longest!.seconds - 20) < 0.01 && abs(u.time.longest!.time - Self.start - 7) < 0.01)
        #expect(u.clicks == .init(byElement: 1, byCoordinates: 1) && u.vms == [.init(name: "v", image: "sequoia", os: "15.6.1", known: true)])
        #expect(u.findings.map(\.kind) == [.vain, .pauses, .sleeps] && u.findings.map(\.count) == [2, 1, 2] && u.findings[1].advice?.contains("still") == true)
        #expect(u.longest.map(\.words).first == "screenshot" && u.longest.contains { $0.words.hasPrefix("click 1,2; pause 1500 ms; click \"Save\"") })
    }

    @Test func ofAFailedInputOnlyWhatWasDoneCounts() throws {
        defer { done() }
        let input = #"{"actions":[{"action":"wait","ms":300},{"action":"click","element":{"name":"A"}},{"action":"wait","for":{"kind":"window","app":"B"}},{"action":"click","x":1,"y":1},{"action":"wait","ms":9000}]}"#
        let e = ViyError(.timeout, "Action 3 of 5 failed. Actions 1 to 2 are done; what comes after it was not.\nWaited 10 s in vain for: window B.")
        agent([call(0, "vm_input", 11, e)]); machine([inVM(0, "vm.input", 11, input, e)])
        let u = try usage()
        #expect(abs(u.time.waiting - 10.3) < 0.01 && u.clicks == .init(byElement: 1, byCoordinates: 0) && u.failed == 1)
        #expect(u.findings.map(\.text) == ["1 call failed: 1 timeout", "1 wait went on until the time ran out", "1 pause of a fixed time"])
        // A pause that short is not worth a word.
        #expect(u.findings[2].advice == nil)
    }

    // MARK: What is worth a look

    @Test func repeatedCallsAndLooks() throws {
        defer { done() }
        let picture = [JournalSize.Picture(width: 640, height: 400)]
        let ask = #"{"id":"c1-k7mq"}"#, ls = #"{"shell":"ls"}"#, id = #"{"shell":"id"}"#
        agent([
            call(0, "vm_exec"), call(3, "vm_exec"), call(6, "vm_exec"), call(9, "vm_exec"), call(12, "vm_exec"), call(15, "vm_exec"),
            // A look between two equal calls changes nothing for them; a file for the person is no look.
            call(18, "vm_exec"), call(21, "vm_screenshot"), call(24, "vm_screenshot", pictures: picture), call(27, "vm_elements"), call(30, "vm_exec"), call(33, "vm_state"),
        ])
        machine([ls, ls, id, ask, ask, ask].enumerated().map { inVM(Double($0) * 3, "vm.exec", 0.1, $1) } + [inVM(18, "vm.exec", 0.1, ls), inVM(21, "vm.screenshot", 0.1, "{}"), inVM(24, "vm.screenshot", 0.1, "{}"), inVM(27, "vm.elements", 0.1, "{}"), inVM(30, "vm.exec", 0.1, ls)])
        let f = try usage().findings
        #expect(f.map(\.kind) == [.polled, .repeated, .looks] && f.map(\.count) == [2, 2, 1])
        #expect(f[0].advice?.contains("vm_wait_for") == true && f[1].text == "2 calls the same as the one before, most of all: run ls")
        #expect(f[2].tokens == TokenEstimate.written(.init(asked: 50, text: 100)) + 45 + 50 + 345)
    }

    @Test func withoutTheJournalOfTheVMItSaysSo() throws {
        defer { done() }
        agent([call(0, "vm_wait_for", 4), call(10, "vm_input", 2)])
        let u = try usage()
        #expect(u.vms == [.init(name: "v", known: false)] && u.time.waiting == 4 && u.findings.isEmpty)
        #expect(u.lines(.gmt)[1].hasPrefix("VM v  its journal has nothing of this run"))
    }

    @Test func methodsBelongToTools() {
        func of(_ m: String, _ t: String) -> Bool { JournalEntry(time: 0, client: "", action: m).isOf(t) }
        #expect(of("vm.input", "vm_input") && of("vm.record_start", "vm_record") && of("vm.net_set", "vm_network") && of("vm.net", "vm_network") && of("vm.net_capture_stop", "vm_network_capture"))
        #expect(!of("vm.element_action", "vm_elements") && !of("vm.exec", "vm_input"))
    }

    // MARK: Text

    @Test func fitsOnOneScreen() throws {
        defer { done() }
        let tools = ["vm_input", "vm_screenshot", "vm_elements", "vm_exec", "vm_state", "vm_copy", "vm_events", "vm_wait_for"]
        agent((0..<80).map { call(Double($0) * 5, tools[$0 % 8], 2, $0 % 9 == 0 ? .init(.timeout, "x") : nil) })
        machine((0..<80).map { inVM(Double($0) * 5, tools[$0 % 8].replacing("vm_", with: "vm."), 2, #"{"shell":"sleep 1","actions":[{"action":"wait","ms":1200}]}"#) })
        var u = try usage()
        u.real = RealUsage(models: [.init(model: "m", requests: 3, input: 1, cacheWritten: 2000, cacheRead: 1_500_000, output: 900, thinking: 100)], requests: 3, seconds: 400, person: 0, contextAtFirst: 8000, contextAtMost: 90_000, compactions: 1, compacting: 40, calls: 80, otherCalls: 2, subagents: 0)
        let lines = u.lines(.gmt)
        #expect(lines.count <= 45 && lines.allSatisfy { $0.count <= 160 })
        #expect(lines[0] == "Run mcp-1  claude-code 2  ViyVM 0.2.0  2026-12-23 04:26:40 – 04:33:17" && lines.contains("  and 2 other tools, 20 calls, 3.9k tokens"))
        #expect(lines.contains("  m: 3 requests, new 2.0k, from the cache 1.5M, written 900 (thinking 100)"))
        #expect(!lines.contains { $0.contains("--transcript") })
    }

    @Test func twoRunsShowOnlyDifferencesThatMatter() throws {
        defer { done() }
        agent((0..<20).map { call(Double($0) * 10, "vm_input", 1) } + [call(200, "vm_screenshot", 1)])
        agent((0..<8).map { call(1000 + Double($0) * 10, "vm_input", 1) } + (0..<4).map { call(1080 + Double($0) * 10, "vm_screenshot", 1, pictures: [.init(width: 640, height: 400)]) }, client: "mcp-2", began: 1000)
        let runs = try [home.agentRun("mcp-1"), home.agentRun("mcp-2")].map { Usage($0, home: home) }, lines = Usage.lines(runs[0], runs[1], .gmt)
        func row(_ name: String) -> [Substring]? { lines.first { $0.hasPrefix(name) }?.dropFirst(24).split(separator: #/ {2,}/#) }
        #expect(row("Calls ") == ["21", "12", "−43 %"] && row("  vm_screenshot") == ["1", "4", "× 4.0"] && row("Pictures") == ["0", "4", "new"])
        #expect(row("  failed") == ["0", "0"] && lines.count <= 40)
        #expect(!Usage.lines(runs[0], runs[0], .gmt).contains { $0.contains("%") || $0.contains("×") })
    }

    @Test(arguments: [(0.04, "0.0 s"), (9.94, "9.9 s"), (9.96, "10 s"), (59.6, "1 min 0 s"), (673, "11 min 13 s"), (3840, "1 h 4 min")]) func durations(s: Double, text: String) { #expect(duration(s) == text) }
    @Test(arguments: [(999, "999"), (1000, "1.0k"), (9960, "10k"), (999_499, "999k"), (999_500, "1.0M"), (12_345_678, "12M")]) func shortNumbers(n: Int, text: String) { #expect(short(n) == text) }
}
