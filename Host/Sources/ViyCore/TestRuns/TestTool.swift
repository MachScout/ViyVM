import Foundation
import ViyProtocol

/// What starts the tests of a package and reads their results: `swift test` or pytest.
protocol TestTool: Sendable {
    /// Gets ready what all systems share, and says in which parts the tests run: a process for each, nil for all in one.
    func prepare(_ t: TestTask) throws -> [String?]
    /// Runs a part of the tests, or only those of `again`. They put what they attach into `files`.
    func run(_ t: TestTask, on system: SystemRun, _ part: String?, again: [TestResult]?, files: URL) throws -> TestOutput
}

/// What the tests of one process gave. The paths of their files are still those where they were written.
struct TestOutput {
    var results: [TestResult] = [], notes: [String] = [], problem: String?
}

/// What a tool needs for its work.
struct TestTask: Sendable {
    let package: URL, settings: TestSettings
    var environment: [String: String]
    let stop: TestStop
    /// Gets everything that the programs write.
    let log: URL
    /// Whether no other process runs the same tests meanwhile.
    let isAlone: Bool
    let tell: @Sendable (TestNews) -> Void, note: @Sendable (String) -> Void

    /// What the log got since it had this length.
    func tail(from start: UInt64) -> String {
        guard let f = try? FileHandle(forReadingFrom: log), let end = try? f.seekToEnd() else { return "" }
        try? f.seek(toOffset: max(start, end > 200_000 ? end - 200_000 : 0))
        return String(decoding: (try? f.readToEnd()) ?? Data(), as: UTF8.self)
    }
    var length: UInt64 { get throws { try FileHandle(forReadingFrom: log).seekToEnd() } }

    static func temporary() -> URL { FileManager.default.temporaryDirectory.appending(path: "viy-test-\(UUID().uuidString)") }
}
