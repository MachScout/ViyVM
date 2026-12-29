import Foundation
import Testing
@testable import ViyCore
import ViyProtocol
@testable import ViyTest

/// Gives one answer after the other; the last one again and again.
private final class Changing: ViyTest.Runner, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [SystemChanges], _asked: [SystemChangesRequest] = []
    init(_ a: [SystemChange]..., unknown: [SystemUnknown] = []) { answers = a.map { SystemChanges(mark: SystemMarkInfo(name: "m", date: Date(), files: 1, seconds: 1), changes: $0, unknown: unknown) } }
    var asked: [SystemChangesRequest] { lock.withLock { _asked } }
    func call(_ method: String, _ params: JSONValue, timeout: Double) async throws -> (result: JSONValue, data: Data?) {
        switch method {
        case "vm.system_mark":
            let r: SystemMarkRequest = try params.decode()
            return (try JSONValue(encoding: SystemMarkAnswer(mark: SystemMarkInfo(name: r.name ?? "", date: Date(), files: 1, seconds: 1), unknown: [SystemUnknown(.rights, "closed")], dropped: [])), nil)
        case "vm.system_changes":
            let r: SystemChangesRequest = try params.decode()
            return (try JSONValue(encoding: lock.withLock { _asked.append(r); return answers.count > 1 ? answers.removeFirst() : answers[0] }), nil)
        default: return (.object([:]), nil)
        }
    }
    var vm: VM { VM(name: "test-x", image: "img", os: .v(27, 0), runner: self, interval: 0.005, grace: 0.02) }
}

@Suite struct SystemExpectationTests {
    private static let app = [SystemChange(.added, .files, "/Applications/X.app", facts: ["type": "folder"]), SystemChange(.added, .files, "/Applications/X.app/Contents/x", facts: ["type": "file", "size": "10"])]
    private static let daemon = SystemChange(.added, .daemons, "com.example.x", facts: ["starts": "/x"]), log = SystemChange(.added, .files, "/Library/Logs/X", facts: ["type": "folder"])

    private func problems(_ c: [SystemChange], _ wanted: [SystemExpectation], _ others: [SystemExpectation]? = nil, unknown: [SystemUnknown] = []) -> [String] {
        SystemExpectation.problems(SystemChanges(mark: SystemMarkInfo(name: "m", date: Date(), files: 1, seconds: 1), changes: c, unknown: unknown), wanted: wanted, others: others, unknown: [.permissions])
    }

    @Test func namesAndStars() {
        func means(_ e: SystemExpectation, _ c: SystemChange) -> Bool { e.means(c) }
        #expect(means(.added(.daemons, "com.example.*"), Self.daemon) && means(.any(.daemons, "*.x"), Self.daemon) && !means(.removed(.daemons, "com.example.x"), Self.daemon) && !means(.added(.agents, "com.example.x"), Self.daemon))
        #expect(!means(.added(.daemons, "com.example.x*example.x"), Self.daemon) && means(.added(.daemons, "com*ple*x"), Self.daemon))
        #expect(means(.added(.certificates, "Example CA"), SystemChange(.added, .certificates, "Example CA ca76f031ecfc", facts: ["name": "Example CA"])))
        #expect(means(.added(.backgroundItems, "a.b"), SystemChange(.added, .backgroundItems, "a.b (user 501)")))
        #expect(means(.added(.files, "/opt/a[1]?"), SystemChange(.added, .files, "/opt/a[1]?")))
        // A folder covers what is in it, but is not a file with a similar name.
        let e = SystemExpectation.added(.files, "/Applications/X.app")
        #expect(e.covers(Self.app[1]) && !e.means(Self.app[1]) && !e.covers(SystemChange(.added, .files, "/Applications/X.app-old")) && !e.covers(SystemChange(.changed, .files, "/Applications/X.app/Contents/x")))
    }

    @Test func messagesTellWhatIsThere() {
        #expect(problems(Self.app + [Self.daemon], [.added(.files, "/Applications/X.app")]).isEmpty)
        #expect(problems(Self.app, [.added(.daemons, "com.example.x")]) == ["Not added in launch daemons: com.example.x; nothing changed there"])
        #expect(problems([Self.daemon], [.added(.daemons, "com.example.y")]) == ["Not added in launch daemons: com.example.y\n  There: + com.example.x: starts /x"])
        #expect(problems(Self.app + [Self.daemon, Self.log], [.added(.files, "/Applications/X.app")], []) == ["Nobody expected (2):\n  files: + /Library/Logs/X (empty folder)\n  launch daemons: + com.example.x: starts /x"])
        #expect(problems(Self.app + [Self.log], [.added(.files, "/Applications/X.app")], [.any(.files, "/Library/Logs/*")]).isEmpty)
    }

    /// What nobody could read is neither right nor wrong, and a test has to hear of it.
    @Test func whatIsUnknownIsNotTakenForNothing() {
        #expect(problems([], [.added(.permissions, "x")], unknown: [SystemUnknown(.permissions, "closed")]) == ["Nobody can tell whether this was added in permissions: x: closed"])
        #expect(problems([], [], [], unknown: [SystemUnknown(.permissions, "closed")]).isEmpty)
        #expect(problems([], [], [], unknown: [SystemUnknown(.daemons, "closed")]) == ["Nobody can tell what changed in launch daemons: closed"])
        #expect(problems([], [], nil, unknown: [SystemUnknown(.daemons, "closed")]).isEmpty)
    }

    @Test func itWaitsUntilTheInstallerIsReady() async throws {
        let r = Changing([], Self.app, Self.app + [Self.daemon]), mark = try await r.vm.markSystem()
        #expect(mark.name.hasPrefix("test-") && mark.unknown == ["rights": "closed"])
        try await r.vm.expectSystem(since: mark, .added(.files, "/Applications/X.app"), .added(.daemons, "com.example.x"), nothingElse: true, within: 5)
        #expect(r.asked.count == 3 && r.asked[0] == SystemChangesRequest(mark: mark.name, all: true))
        let text = await message { try await r.vm.expectSystem(since: mark, allowing: [.any(.files, "*")]) }
        #expect(text.contains("nothingElse: true") && r.asked.count == 3)
    }

    @Test func whatIsLeftIsTold() async throws {
        let r = Changing([Self.log]), mark = try await r.vm.markSystem()
        let text = await message { try await r.vm.expectNothingLeft(since: mark, within: 0.05) }
        #expect(text.contains("The system is not as it was") && text.contains("+ /Library/Logs/X"))
        try await r.vm.expectNothingLeft(since: mark, except: [.any(.files, "/Library/Logs/X")], within: 1)
    }
}
