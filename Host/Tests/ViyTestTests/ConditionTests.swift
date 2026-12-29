import Foundation
import Synchronization
import Testing
import ViyProtocol
@testable import ViyTest

/// Remembers the changes and answers each with the next result.
private final class Desk: ViyTest.Runner {
    private let seen = Mutex<[ConditionChange]>([]), answers: Mutex<[ConditionResult]>, code: ViyError.Code?
    init(_ answers: ConditionResult..., failing code: ViyError.Code? = nil) { self.answers = Mutex(answers); self.code = code }
    var changes: [ConditionChange] { seen.withLock { $0 } }

    func call(_ method: String, _ params: JSONValue, timeout: Double) async throws -> (result: JSONValue, data: Data?) {
        switch method {
        case "vm.conditions_set":
            let c: ConditionChange = try params.decode()
            seen.withLock { $0.append(c) }
            if let code { throw ViyError(code, "The guest tools of this VM (0.1.0) don't know conditions.", hint: "Update them: viy tools update <vm>") }
            return (try JSONValue(encoding: answers.withLock { $0.isEmpty ? ConditionResult(state: .init()) : $0.removeFirst() }), nil)
        case "vm.events": return (try JSONValue(encoding: EventsPage(events: [], cursor: "r-1", remaining: 0)), nil)
        case "vm.exec": return (try JSONValue(encoding: ExecResult(status: 0, output: "  77 /Applications/A.app/Contents/MacOS/A\n  78 /usr/libexec/b\n", errors: "")), nil)
        default: return (.object([:]), nil)
        }
    }
    var vm: VM { VM(name: "test-x", image: "img", os: .v(15, 6), runner: self, interval: 0.005, grace: 0.02) }
}

@Suite struct VMConditionTests {
    @Test func theDescriptionNamesAMachineAndStaysTheSame() {
        #expect("\(VMCondition.language("uk"))" == "language=uk" && "\(VMCondition.language("uk", everywhere: true))" == "language=uk restart")
        #expect("\(VMCondition.freeSpace(megabytes: 500))" == "freeSpace=500000000" && "\(VMCondition.moreContrast())" == "moreContrast=true")
        #expect("\([VMCondition.time("+30d"), .appearance(.dark)])" == "[time=+30d, appearance=dark]")
        #expect(Set([VMCondition.accent(.red), .accent(.red), .accent(.blue)]).count == 2)
    }

    @Test func allAreSetTogetherAndTheLaterOneCounts() async throws {
        let d = Desk()
        try await VMCondition.apply([.language("uk"), .timeZone("Europe/Kyiv"), .language("de")], to: d.vm)
        #expect(d.changes == [ConditionChange(language: "de", timeZone: "Europe/Kyiv")])
        try await VMCondition.apply([], to: d.vm)
        #expect(d.changes.count == 1)
    }

    @Test func onlyWhatATestChangedGoesBack() async throws {
        let d = Desk(), vm = d.vm
        try await VMCondition.apply([.appearance(.dark)], to: vm)
        try await vm.conditionsBack()
        #expect(d.changes.count == 1)
        try await vm.conditions.set(.freeSpace(megabytes: 500))
        try await vm.conditionsBack(); try await vm.conditionsBack()
        #expect(d.changes.dropFirst(2) == [ConditionChange(reset: true, appearance: .dark)])
    }

    @Test func aTimeBeginsAnewForEveryTest() async throws {
        let d = Desk(), vm = d.vm
        try await VMCondition.apply([.time("2027-03-28 01:59:50"), .appearance(.dark)], to: vm)
        try await vm.conditionsBack()
        #expect(d.changes.last == ConditionChange(time: "2027-03-28 01:59:50"))
        try await vm.conditions.set(.time("+1d"))
        try await vm.conditions.reset()
        #expect(d.changes.last == ConditionChange(reset: true, time: "2027-03-28 01:59:50", appearance: .dark))
    }

    /// Finder has to get its old language back too, and what runs after the restart was not opened by a test.
    @Test func aRestartIsTakenBackWithARestart() async throws {
        let d = Desk(ConditionResult(state: .init(), restarted: true)), vm = d.vm
        #expect(vm.first.isEmpty)
        try await vm.conditions.set(.language("uk", everywhere: true))
        #expect(vm.first == [77])
        try await vm.conditionsBack()
        #expect(d.changes.last == ConditionChange(reset: true, restart: true))
    }

    @Test func whatDidNotWorkIsTold() async {
        let failed = ConditionResult(steps: [.init(.appearance, .set, value: "dark"), .init(.moreContrast, .failed, problem: "this macOS lets only System Settings change it")], state: .init())
        let d = Desk(failed), vm = d.vm
        #expect(await message { try await vm.conditions.set(.appearance(.dark), .moreContrast()) } == "macOS 15.6 did not take every condition. more contrast: FAILED, this macOS lets only System Settings change it")
        // The one that worked still has to go back.
        try? await vm.conditionsBack()
        #expect(d.changes.last?.reset == true)
        let old = Desk(failing: .toolsOutdated).vm
        #expect(await message { try await VMCondition.apply([.lessMotion()], to: old) }.contains("viy tools update"))
        let none = Desk()
        #expect(await message { try await none.vm.conditions.set(.freeSpace(megabytes: 5)) }.contains("too little") && none.changes.isEmpty)
    }

    @Test func oneApplicationInAnotherLanguage() throws {
        #expect(try LanguageTag.arguments(language: "uk", region: "UA") == ["-AppleLanguages", "(\"uk\")", "-AppleLocale", "uk_UA"])
        #expect(throws: ViyError.self) { try LanguageTag.arguments(language: "Ukrainian language", region: nil) }
    }
}
