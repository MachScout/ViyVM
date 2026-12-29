import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

/// Lines in the form of Claude Code 2.1, with made-up contents.
@Suite struct TranscriptTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "transcript-\(UUID().uuidString)")
    private func at(_ s: Double) -> String { Date(timeIntervalSince1970: 1_798_000_000 + s).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
    private func order(_ s: Double, _ more: String = #","origin":{"kind":"human"}"#) -> String { #"{"type":"user","timestamp":"\#(at(s))","message":{"role":"user","content":"SECRET do it"}\#(more)}"# }
    private func answer(_ s: Double) -> String { #"{"type":"user","timestamp":"\#(at(s))","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":[{"type":"text","text":"SECRET"}]}]}}"# }
    private func model(_ s: Double, _ id: String, _ tools: [String], read: Int = 1000, out: Int = 10, model: String = "m-1", more: String = "") -> String {
        let blocks = tools.map { #"{"type":"tool_use","id":"t","name":"\#($0)","input":{"shell":"SECRET"}}"# } + (tools.isEmpty ? [#"{"type":"text","text":"SECRET"}"#] : [])
        return #"{"type":"assistant","timestamp":"\#(at(s))","message":{"id":"\#(id)","model":"\#(model)","role":"assistant","content":[\#(blocks.joined(separator: ","))],"usage":{"input_tokens":2,"cache_creation_input_tokens":100,"cache_read_input_tokens":\#(read),"output_tokens":\#(out),"output_tokens_details":{"thinking_tokens":4}\#(more)}}}"#
    }
    private func transcript(_ lines: [String], sub: [String] = []) throws -> Transcript {
        try FileManager.default.createDirectory(at: folder.appending(path: "s/subagents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appending(path: "s.jsonl"))
        if !sub.isEmpty { try Data(sub.joined(separator: "\n").utf8).write(to: folder.appending(path: "s/subagents/agent-1.jsonl")) }
        return try Transcript(folder.appending(path: "s.jsonl"))
    }
    /// Calls at these seconds.
    private func run(_ from: Double, _ to: Double, after: Double? = nil, isLast: Bool = true) throws -> AgentRun {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let f = folder.appending(path: "j.jsonl"); try Data((#"{"kind":"agent","began":1,"viy":"0","client":"mcp-1"}"# + "\n").utf8).write(to: f)
        let e = [from, to].map { JournalEntry(time: 1_798_000_000 + $0, client: "mcp-1", vm: "v", action: "vm_input") }
        return AgentRun(name: "mcp-1", file: try JournalFile(f), entries: e, after: after.map { 1_798_000_000 + $0 }, isLast: isLast)
    }
    private let viy = "mcp__viy__vm_input"

    @Test func aRequestCountsOnceAndTheOrderBeginsTheRun() throws {
        let t = try transcript([
            order(0), model(1, "old", []), order(10),
            // One request in three lines: only its last numbers are right.
            model(12, "a", ["Read"], out: 1), model(13, "a", [viy], out: 5), model(14, "a", [viy], out: 20), answer(15),
            #"{"type":"system","subtype":"compact_boundary","timestamp":"\#(at(20))","compactMetadata":{"durationMs":4000}}"#,
            model(21, "b", [viy], read: 500), answer(22), model(25, "c", []),
            order(60), model(61, "next", [viy]),
        ])
        let r = try t.usage(of: run(13, 22))
        #expect(r.models == [.init(model: "m-1", requests: 3, input: 6, cacheWritten: 300, cacheRead: 2500, output: 40, thinking: 12)] && r.requests == 3)
        #expect(abs(r.seconds - 15) < 0.01 && r.person == 0 && r.contextAtFirst == 1102 && r.contextAtMost == 1102 && r.compactions == 1 && r.compacting == 4)
        #expect(r.calls == 3 && r.otherCalls == 1 && r.subagents == 0)
    }

    @Test func thePersonIsToldFromTheModel() throws {
        // Notes of the program and the summary after a compaction are no orders; one that comes while the agent works is, but nobody waited for it.
        let t = try transcript([
            order(0), model(1, "a", [viy]), answer(2), model(5, "b", []),
            order(8, #","isMeta":true"#), order(9, #","isCompactSummary":true"#), order(65), model(66, "c", [viy]), order(67), answer(68), model(70, "d", []),
        ])
        #expect(t.orders.map(\.waited).map { ($0 * 10).rounded() / 10 } == [0, 60, 0])
        #expect(abs(try t.usage(of: run(1, 67)).person - 60) < 0.01)
    }

    @Test func anotherModelAndAgentsOfItsOwn() throws {
        let advice = #","iterations":[{"type":"message","input_tokens":2,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"output_tokens":10},{"type":"advisor_message","model":"m-2","input_tokens":700,"output_tokens":90}]"#
        let t = try transcript([order(0), model(1, "a", ["Task", viy], more: advice), model(9, "b", [])], sub: [model(3, "s", [viy], read: 0, model: "m-3")])
        let r = try t.usage(of: run(1, 8))
        #expect(Set(r.models.map(\.model)) == ["m-1", "m-2", "m-3"] && r.models.first { $0.model == "m-2" } == .init(model: "m-2", requests: 1, input: 700, cacheWritten: 0, cacheRead: 0, output: 90, thinking: 0))
        #expect(r.requests == 3 && r.subagents == 1 && r.calls == 2 && r.contextAtFirst == 1102)
    }

    @Test func twoRunsUnderOneOrderDoNotShareRequests() throws {
        let t = try transcript([order(0), model(1, "a", [viy]), answer(2), model(150, "b", []), model(200, "c", [viy]), answer(201), model(205, "d", [])])
        #expect(try t.usage(of: run(1, 2, isLast: false)).requests == 1 && t.usage(of: run(200, 201, after: 2)).requests == 3)
    }

    @Test func wrongFilesAreExplained() throws {
        #expect { try transcript([#"{"kind":"vm"}"#, "no JSON"]) } throws: { ($0 as? ViyError)?.message.hasSuffix("is not a transcript of Claude Code.") == true }
        #expect { try Transcript(URL(filePath: "/nowhere/x.jsonl")) } throws: { ($0 as? ViyError)?.message.hasPrefix("Can't read /nowhere/x.jsonl") == true }
        let other = try transcript([order(0), model(1, "a", ["Bash"])])
        // Another conversation, with calls of its own after its last order, but hours before.
        let earlier = try transcript([order(0), model(1, "a", [viy]), answer(2), model(3, "b", [])])
        #expect(throws: ViyError.self) { try earlier.usage(of: run(5000, 5100)) }
        #expect { try other.usage(of: run(1, 2)) } throws: { ($0 as? ViyError)?.message == "The transcript has no calls of ViyVM in the time of the run mcp-1." }
    }

    @Test func nothingOfTheContentsIsKept() throws { #expect(!"\(try transcript([order(0), model(1, "a", [viy]), answer(2)]))".contains("SECRET")) }
}
