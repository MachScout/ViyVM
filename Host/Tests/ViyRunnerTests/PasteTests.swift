import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

@Suite @MainActor struct PasteTests {
    private typealias World = WaitTests.World
    @MainActor final class Sent { var steps: [InputStep] = [], refuse = false }
    private let sent = Sent()
    private func run(_ w: World, _ a: InputAction...) async throws -> InputResult {
        let sent = sent
        return try await InputRun(plan: InputPlan(width: 1280, height: 800, naturalScrolling: true), source: w, send: { s in
            if sent.refuse, !s.isEmpty { throw Control.refusal }
            sent.steps += s
        }, interval: 0.02).run(a)
    }
    private func error(_ body: () async throws -> Void) async -> ViyError? { do { try await body(); return nil } catch { return error as? ViyError } }
    private var keys: [UInt16] { sent.steps.compactMap { if case .key(let code, true, _) = $0 { code } else { nil } } }

    @Test func theTextGoesThroughThePasteboard() async throws {
        let w = World()
        #expect(try await run(w, .paste("Grüße, 世界"), .key("return")) == InputResult())
        #expect(w.lent == ["Grüße, 世界"] && w.waited == [InputRun.pasteLimit] && keys == [9, 36])
        w.paste.restored = false
        #expect(try await run(w, .paste("a")).lines == ["action 1: pasted; what was on the pasteboard before is gone"])
    }

    @Test func whatNobodyTookIsAnError() async throws {
        let w = World(); w.paste.taken = false
        let x = await error { _ = try await run(w, .paste("a"), .key("return")) }
        #expect(x?.code == .timeout && x!.message.contains("Action 1 of 2 failed") && keys == [9])
        // It can't always be told.
        w.paste.taken = nil
        #expect(try await run(w, .paste("a")).lines == ["action 1: pasted; whether the text arrived can't be told, because something in the VM reads the pasteboard by itself"])
    }

    @Test func aPersonWhoTakesControlGetsThePasteboardBack() async throws {
        let w = World(); sent.refuse = true
        #expect(await error { _ = try await run(w, .paste("a")) }?.code == .personInControl)
        #expect(w.lent == ["a"] && w.waited == [0])
    }

    @Test func nothingIsDoneWhenItCanNotWork() async throws {
        let w = World(); w.old = true
        #expect(await error { _ = try await run(w, .key("a"), .paste("b")) }?.code == .toolsOutdated)
        w.old = false
        for t in ["", String(repeating: "x", count: InputPlan.maxPaste + 1)] { #expect(await error { _ = try await run(w, .key("a"), .paste(t)) }?.code == .badRequest) }
        let x = await error { _ = try await run(w, .key("a"), .type("é")) }
        #expect(x?.code == .unmappedCharacter && x?.hint?.contains("paste") == true)
        #expect(sent.steps.isEmpty && w.lent.isEmpty)
    }

    @Test func itIsWrittenLikeTheOthers() throws {
        let a = try JSONDecoder().decode([InputAction].self, from: Data(#"[{"action":"paste","text":"é\n"}]"#.utf8))
        #expect(a == [.paste("é\n")])
        #expect(try JSONDecoder().decode([InputAction].self, from: JSONEncoder().encode(a)) == a)
    }
}
