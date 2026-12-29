import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyTest

/// Keeps what it was asked to do with the mouse and the keyboard.
private final class Hands: ViyTest.Runner, @unchecked Sendable {
    private let lock = NSLock()
    private var _actions: [InputAction] = []
    let error: ViyError?
    init(error: ViyError? = nil) { self.error = error }
    var actions: [InputAction] { lock.withLock { _actions } }

    func call(_ method: String, _ params: JSONValue, timeout: Double) async throws -> (result: JSONValue, data: Data?) {
        switch method {
        case "vm.input":
            let asked: [String: [InputAction]] = try params.decode()
            lock.withLock { _actions += asked["actions"] ?? [] }
            if let error { throw error }
            return (.object([:]), nil)
        case "vm.events": return (try JSONValue(encoding: EventsPage(events: [], cursor: "r-7", remaining: 0)), nil)
        default: return (.object([:]), nil)
        }
    }
    var vm: VM { VM(name: "test-x", image: "img", os: .v(27), runner: self, interval: 0.005, grace: 0.02) }
}

@Suite struct ChooseFileTests {
    @Test func theRunnerGetsThePathAndTheTime() async throws {
        let h = Hands()
        try await h.vm.chooseFile("~/rules.json", within: 3)
        guard case .chooseFile(let path, let ms)? = h.actions.first, h.actions.count == 1 else { Issue.record("\(h.actions)"); return }
        #expect(path == "~/rules.json" && ms == 3000)
    }

    @Test func aRefusalHasTheLineOfTheTest() async throws {
        let h = Hands(error: ViyError(.elementNotFound, "There is no open or save panel."))
        let e = await #expect(throws: VMTestError.self) { try await h.vm.chooseFile("/a.json") }
        #expect(e?.message.contains("no open or save panel") == true && e?.sourceLocation?.fileName == "ChooseFileTests.swift")
    }
}
