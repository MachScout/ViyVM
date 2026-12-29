import MCP
import Testing
import ViyCore
import ViyProtocol
@testable import ViyMCP

@Suite struct UpdateToolTests {
    private let progress = UpdateProgress(phase: .downloading, from: MacBuild(version: "26.4", build: "25E10"), offer: MacOffer(label: "", title: "macOS 27.4 Beta", version: "27.4", beta: true), change: 7)
    private func text(_ c: [Tool.Content]?) -> String { if case .text(let t, _, _)? = c?.first { t } else { "" } }

    @Test func actionsAskTheRunner() throws {
        var asked: [(String, JSONValue)] = []
        func ask(_ a: [String: Value], _ answer: some Encodable) throws -> String {
            text(try UpdateTools.answer("vm_update", .init(a.merging(["vm": "v"]) { x, _ in x })) { m, p, _ in asked.append((m, p)); return try JSONValue(encoding: answer) })
        }
        let status = UpdateStatus(now: progress.from, channel: .init(kind: .beta, macos: 27), offers: [])
        #expect(try ask(["action": "status"], status).contains("Apple offers no beta now."))
        #expect(try ask(["action": "channel", "channel": "beta", "macos": 27], status).contains("developer beta of macOS 27"))
        #expect(try asked.last!.1.decode() as UpdateChannelRequest == .init(channel: .beta, macos: 27))
        #expect(try ask(["action": "install", "accept_license": true], progress).contains("action wait"))
        #expect(try asked.last!.1.decode() as UpdateInstallRequest == .init(acceptLicense: true))
        // Asked for the state first, so that nothing that happened before is waited for.
        #expect(try ask(["action": "wait", "timeout": 5000], progress).contains("downloading"))
        #expect(try asked.last!.1.decode() as UpdateProgressRequest == .init(since: 7, seconds: 600, phases: true) && asked.count == 5)
    }

    @Test func aFailureIsAnErrorAndWrongWordsAskNobody() throws {
        var failed = progress; failed.phase = .failed; failed.error = ViyError(.updateFailed, "It broke.")
        #expect(throws: ViyError.self) { try UpdateTools.answer("vm_update", .init(["vm": "v", "action": "wait"])) { _, _, _ in try JSONValue(encoding: failed) } }
        let never: (String, JSONValue, Double) throws -> JSONValue = { _, _, _ in Issue.record("asked"); return .null }
        #expect(try UpdateTools.answer("vm_list", .init([:]), never) == nil)
        for bad: [String: Value] in [["action": "undo"], [:], ["action": "channel"], ["action": "channel", "channel": "public"]] { #expect(throws: ViyError.self) { try UpdateTools.answer("vm_update", .init(bad), never) } }
    }
}
