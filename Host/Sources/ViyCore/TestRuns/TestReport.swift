import Foundation

/// What `viy test` found out. `report.json` is this; all paths in it begin at the folder of the report.
public struct TestReport: Codable, Equatable, Sendable {
    /// Grows when something in the file changes its meaning.
    public var format = 1
    /// Name of the folder with the tests.
    public var package: String
    /// Version of ViyVM.
    public var viy: String
    public var began: Date
    public var seconds: Double = 0
    public var state = State.running
    /// Why nothing could run, for example because the tests do not build.
    public var problem: String?
    public var notes: [String] = []
    public var systems: [SystemRun] = []

    /// `running` is what stays in the file when `viy test` itself was killed.
    public enum State: String, Codable, Sendable { case running, done, stopped }

    public init(package: String, viy: String, began: Date) { self.package = package; self.viy = viy; self.began = began }

    public func count(_ o: TestOutcome) -> Int { systems.reduce(0) { $0 + $1.count(o) } }

    /// 0 passed, 1 tests failed, 2 not everything could run.
    public var exitCode: Int32 {
        if count(.failed) > 0 { return 1 }
        return problem != nil || state != .done || systems.isEmpty || systems.contains { !$0.isWhole } ? 2 : 0
    }

    /// As in `report.json`.
    public var json: Data { get throws { try Self.encoder.encode(self) } }

    public init(contentsOf folder: URL) throws { self = try Self.decoder.decode(TestReport.self, from: Data(contentsOf: folder.appending(path: "report.json"))) }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; e.dateEncodingStrategy = .iso8601; return e
    }()
    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

public enum TestOutcome: String, Codable, Sendable, CaseIterable {
    case passed
    /// Passed, with an issue that `withKnownIssue` or `xfail` expects.
    case knownIssue
    /// Failed, and passed when it ran again.
    case unstable
    case failed, skipped
    /// It had no turn before the run ended.
    case notRun

    public var word: String {
        switch self {
        case .passed: "passed"
        case .knownIssue: "known issue"
        case .unstable: "unstable"
        case .failed: "failed"
        case .skipped: "skipped"
        case .notRun: "not run"
        }
    }
    var isGood: Bool { self == .passed || self == .knownIssue }
}

/// The tests on one image.
public struct SystemRun: Codable, Equatable, Sendable {
    public var image: String
    /// Version of macOS, as the image tells it.
    public var os: String?
    /// Name of the Mac, as `--macs` calls it: `here` for this one. Nil when nobody asked for Macs.
    public var mac: String?
    public var seconds: Double = 0
    /// Why not everything ran.
    public var problem: String?
    public var notes: [String] = []
    /// Everything that `swift test` or pytest wrote.
    public var log: String?
    public var tests: [TestResult] = []

    public init(image: String, os: String? = nil, mac: String? = nil) { self.image = image; self.os = os; self.mac = mac }

    public func count(_ o: TestOutcome) -> Int { tests.lazy.filter { $0.outcome == o }.count }
    public var isWhole: Bool { problem == nil && !tests.isEmpty && count(.notRun) == 0 }
    public var title: String { os.map { "macOS \($0)" } ?? image }
    /// Where it ran, for a line under the title.
    public var place: String { [os == nil ? nil : image, mac.map(TestMac.name)].compactMap { $0 }.joined(separator: " ") }
    /// All in one line.
    public var name: String { place.isEmpty ? title : "\(title) (\(place))" }
    /// Without the Mac. A CI system knows a test by it, whichever Mac takes it.
    var system: String { os == nil ? image : "\(title) (\(image))" }
    /// Of folders and links.
    var key: String { [mac, image].compactMap { $0 }.joined(separator: "-") }
    public var summary: String {
        let parts = TestOutcome.allCases.compactMap { o in count(o) > 0 ? "\(count(o)) \(o.word)" : nil }
        return parts.isEmpty ? "no tests" : parts.joined(separator: ", ")
    }

    /// Puts the results of another run in: of tests that failed or had no turn before, or of another target.
    mutating func add(_ new: [TestResult]) {
        for r in new {
            guard let i = tests.firstIndex(where: { $0.id == r.id }) else { tests.append(r); continue }
            tests[i].add(r)
        }
    }
}

public struct TestResult: Codable, Equatable, Sendable {
    /// Of Swift Testing: target, suites, name, file and line. Of pytest: its node ID. The same on all systems, and never the same for two tests.
    public var id: String
    /// Of Swift; the module of a test of pytest.
    public var target: String
    /// Suites around it, from outside to inside, as a person called them; empty for a test outside of suites.
    public var suites: [String]
    /// Its display name, or that of its function.
    public var name: String
    /// Path from the package, when the test lies in it.
    public var file: String?
    public var line: Int?
    public var outcome: TestOutcome
    /// Why it was skipped.
    public var reason: String?
    /// Of the last time it ran; without the wait for its turn.
    public var seconds: Double?
    /// Each time it ran. More than one with `--retry`.
    public var attempts: [TestAttempt]

    mutating func add(_ r: TestResult) {
        guard r.outcome != .notRun else { return }
        let failed = attempts.contains { $0.outcome == .failed }
        attempts += r.attempts; reason = r.reason; seconds = r.seconds
        outcome = !failed ? r.outcome : r.outcome.isGood ? .unstable : .failed
    }
}

public struct TestAttempt: Codable, Equatable, Sendable {
    public var outcome: TestOutcome
    public var seconds: Double?
    /// Name of the VM.
    public var machine: String?
    public var issues: [TestIssue] = []
    public var files: [TestFile] = []
}

public struct TestIssue: Codable, Equatable, Sendable {
    public var text: String
    /// The values of the expectation, for example.
    public var details: [String] = []
    /// Which arguments, of a test that has some.
    public var arguments: String?
    public var file: String?
    public var line: Int?
    /// Expected with `withKnownIssue` or `xfail`.
    public var isKnown = false

    /// `Login.swift:41`, for people.
    public var place: String? { file.map { ($0 as NSString).lastPathComponent + (line.map { ":\($0)" } ?? "") } }
}

/// Something that a test attached.
public struct TestFile: Codable, Equatable, Sendable {
    public var name: String
    public var path: String
    public var arguments: String?

    enum Kind { case picture, film, other }
    var kind: Kind {
        switch (path as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "webp": .picture
        case "mp4", "mov": .film
        default: .other
        }
    }
}

extension TestReport {
    /// Every test once, in the order of targets, suites and lines, with its result on each system.
    struct Row { var test: TestResult, results: [TestResult?] }
    var rows: [Row] {
        var all: [String: Row] = [:]
        for (i, s) in systems.enumerated() {
            for t in s.tests { all[t.id, default: Row(test: t, results: Array(repeating: nil, count: systems.count))].results[i] = t }
        }
        return all.values.sorted { a, b in
            let (x, y) = (a.test, b.test)
            if x.target != y.target { return x.target < y.target }
            if x.suites != y.suites { return x.suites.lexicographicallyPrecedes(y.suites) }
            return (x.file ?? "", x.line ?? 0, x.id) < (y.file ?? "", y.line ?? 0, y.id)
        }
    }

    /// Names that two tests share, for example private functions of two files: they are shown with their file.
    func label(_ t: TestResult, among tests: [TestResult]) -> String {
        guard tests.contains(where: { $0.id != t.id && $0.target == t.target && $0.suites == t.suites && $0.name == t.name }), let f = t.file else { return t.name }
        return "\(t.name) (\((f as NSString).lastPathComponent)\(t.line.map { ":\($0)" } ?? ""))"
    }
}

/// `4.2 s`, `3 min 12 s`.
public func spoken(_ seconds: Double) -> String {
    if seconds < 0.05 { return "0 s" }
    if seconds < 10 { return String(format: "%.1f s", seconds) }
    let s = Int(seconds.rounded())
    return s < 60 ? "\(s) s" : s < 3600 ? "\(s / 60) min \(s % 60) s" : "\(s / 3600) h \(s % 3600 / 60) min"
}
