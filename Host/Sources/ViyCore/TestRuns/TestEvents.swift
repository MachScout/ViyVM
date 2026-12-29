import Foundation
import ViyProtocol

/// Tells `viy test` which test has the VM. Swift Testing starts all tests at once and ViyTest lets them take turns, so its own times
/// include the wait, and after a crash nothing else says which test it was. One line of JSON in the file that VIY_TEST_TURNS names.
public struct TestTurn: Codable, Equatable, Sendable {
    public static let variable = "VIY_TEST_TURNS"
    public var test, vm, image: String
    public var time: Double
    public var ends: Bool

    public init(test: String, vm: String, image: String, ends: Bool, time: Double = Date().timeIntervalSince1970) { self.test = test; self.vm = vm; self.image = image; self.ends = ends; self.time = time }

    /// Does nothing when nobody asked. One write, so that a crash right after it loses nothing.
    public func tell(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let path = environment[Self.variable], !path.isEmpty, let json = try? JSONEncoder().encode(self) else { return }
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = (json + Data("\n".utf8)).withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }
}

/// One run of `swift test`, put together from its event stream.
///
/// Version 0 of the stream is asked for: it is the one that names the arguments of a failed case, and editors read it too. What was seen
/// with Swift 6.4: `--xunit-output` has no lines, no files and no arguments; a crash leaves the event stream as far as it came, but only
/// when `swift test` runs a single test product, because it writes those of several into one file at the end. Newer versions of the
/// stream name some fields differently, so both names are read, and what is missing is left out.
struct TestRun {
    private struct Seen {
        var name: String, file: String?, line: Int?
        var began: Double?, ended: Double?
        var skipped = false, reason: String?
        var issues: [TestIssue] = [], files: [TestFile] = []
        var turnBegan: Double?, turns = 0.0, hadTurn = false, vm: String?
    }
    private var tests: [String: Seen] = [:], order: [String] = []
    /// Suites by their id, with the name for people.
    private var suites: [String: String] = [:]
    /// Issues outside of any test.
    private(set) var loose: [TestIssue] = []
    private(set) var ended = false
    private(set) var images: Set<String> = []
    let package: String

    init(package: URL) { self.package = package.resolvingSymlinksInPath().path }

    /// Tests that this run is about; known before the first of them begins.
    var count: Int { order.count }

    enum News: Equatable { case began, turn(String), over(String) }

    /// Takes a line of the event stream. Lines of a kind that is not known are left out: the stream may grow.
    @discardableResult
    mutating func event(_ line: Data) -> News? {
        guard let e = try? JSONDecoder().decode(JSONValue.self, from: line), let p = e["payload"] else { return nil }
        let id = p["testID"]?.string ?? "", time = p["instant"]?["since1970"]?.double
        if e["kind"]?.string == "test" {
            guard let id = p["id"]?.string, let name = p["name"]?.string else { return nil }
            if p["kind"]?.string == "suite" { suites[id] = p["displayName"]?.string ?? name; return nil }
            let at = place(p["sourceLocation"])
            if tests[id] == nil { order.append(id) }
            tests[id] = Seen(name: p["displayName"]?.string ?? name.replacingOccurrences(of: "`", with: ""), file: at.file, line: at.line)
            return nil
        }
        let texts = (p["messages"]?.array ?? []).compactMap { m in m["text"]?.string.map { (m["symbol"]?.string ?? "", $0) } }
        let comments = (p["_comments"]?.array ?? []).compactMap(\.string)
        switch p["kind"]?.string {
        case "runStarted": return .began
        case "runEnded": ended = true
        case "testStarted": tests[id]?.began = time
        case "testSkipped", "testCancelled":
            guard tests[id] != nil else { return nil }
            tests[id]!.skipped = true; tests[id]!.reason = comments.isEmpty ? Self.reason(texts.first?.1) : comments.joined(separator: " ")
            // A cancelled test still ends.
            if p["kind"]?.string == "testSkipped" { return .over(id) }
        case "testEnded":
            guard tests[id] != nil else { return nil }
            tests[id]!.ended = time
            return .over(id)
        case "issueRecorded":
            let i = p["issue"], at = place(i?["sourceLocation"] ?? p["_sourceLocation"]), known = i?["isKnown"]?.bool ?? false
            // A warning is no failure. Version 0 leaves them out.
            guard known || i?["isFailure"]?.bool != false else { return nil }
            let issue = TestIssue(text: texts.first?.1 ?? "An issue without a text", details: texts.dropFirst().map(\.1), arguments: p["_testCase"]?["displayName"]?.string.flatMap { $0.isEmpty ? nil : $0 }, file: at.file, line: at.line, isKnown: known)
            if tests[id] != nil { tests[id]!.issues.append(issue) } else { loose.append(issue) }
        case "valueAttached":
            guard tests[id] != nil, let path = p["attachment"]?["path"]?.string else { return nil }
            let name = p["attachment"]?["_preferredName"]?.string ?? (path as NSString).lastPathComponent
            tests[id]!.files.append(TestFile(name: name, path: path, arguments: p["_testCase"]?["displayName"]?.string.flatMap { $0.isEmpty ? nil : $0 }))
        default: break
        }
        return nil
    }

    /// Takes a line of `TestTurn`.
    @discardableResult
    mutating func turn(_ line: Data) -> News? {
        guard let t = try? JSONDecoder().decode(TestTurn.self, from: line), var s = tests[t.test] else { return nil }
        images.insert(t.image); s.vm = t.vm; s.hadTurn = true
        if t.ends, let b = s.turnBegan { s.turns += t.time - b; s.turnBegan = nil } else if !t.ends { s.turnBegan = t.time }
        tests[t.test] = s
        return t.ends ? nil : .turn(t.test)
    }

    /// With the suites, for a line of its own.
    func label(_ id: String) -> String { (parents(id).1 + [tests[id]!.name]).joined(separator: " › ") }

    /// What is known when the process is gone. `last` is what it said at its end, if it ended before its time. A test that was
    /// stopped by a person did not fail.
    func results(last: String? = nil, stopped: Bool = false) -> [TestResult] {
        let culprits = stopped ? [] : culprits
        return order.map { result($0, culprits.contains($0) ? last ?? "" : nil) }
    }
    func result(_ id: String, _ last: String? = nil) -> TestResult {
        var s = tests[id]!
        if let last { s.issues.append(TestIssue(text: "The test process ended while this test ran.", details: last.isEmpty ? [] : [last], file: s.file, line: s.line)) }
        let outcome: TestOutcome = s.issues.contains { !$0.isKnown } ? .failed : s.skipped ? .skipped : s.ended == nil ? .notRun : s.issues.isEmpty ? .passed : .knownIssue
        let time: Double? = s.skipped ? nil : s.hadTurn ? s.turns : s.began.flatMap { b in s.ended.map { $0 - b } }
        let (target, around) = parents(id)
        return TestResult(id: id, target: target, suites: around, name: s.name, file: s.file, line: s.line, outcome: outcome, reason: s.reason, seconds: time,
                          attempts: outcome == .notRun ? [] : [TestAttempt(outcome: outcome, seconds: time, machine: s.vm, issues: s.issues, files: s.files)])
    }

    /// The test that ran when the process ended before its time: the one with the VM, or the only one that had begun. With several
    /// nobody can say.
    var culprits: [String] {
        if ended { return [] }
        let withVM = order.filter { tests[$0]!.turnBegan != nil }
        if !withVM.isEmpty { return withVM }
        let open = order.filter { tests[$0]!.began != nil && tests[$0]!.ended == nil && !tests[$0]!.skipped }
        return open.count == 1 ? open : []
    }

    /// `UITests.Login/Inner/opens()/A.swift:19:28` is target, suites, function and place.
    private func parents(_ id: String) -> (String, [String]) {
        let target = String(id.prefix { $0 != "." })
        var around = suites.filter { id.hasPrefix($0.key + "/") }.sorted { $0.key.count < $1.key.count }.map(\.value)
        // Types without `@Suite` may not be told as suites.
        if around.isEmpty {
            var parts: [String] = [], quoted = false, now = ""
            for c in id.dropFirst(target.count + 1) { if c == "`" { quoted.toggle() } else if c == "/", !quoted { parts.append(now); now = "" } else { now.append(c) } }
            around = Array(parts.dropLast())
        }
        return (target, around)
    }

    private func place(_ l: JSONValue?) -> (file: String?, line: Int?) {
        guard let l, let path = l["filePath"]?.string ?? l["_filePath"]?.string else { return (nil, nil) }
        let real = URL(filePath: path).resolvingSymlinksInPath().path
        // From the package, so that the report tells nothing about the folders of this Mac.
        return (real.hasPrefix(package + "/") ? String(real.dropFirst(package.count + 1)) : l["fileID"]?.string ?? (path as NSString).lastPathComponent, l["line"]?.int)
    }

    /// Of `Test later() skipped: "waits"` the part that a person wrote.
    private static func reason(_ text: String?) -> String? {
        guard let r = text?.range(of: "skipped: ") else { return nil }
        return text![r.upperBound...].trimmingCharacters(in: ["\""])
    }
}

private extension JSONValue {
    var array: [JSONValue]? { if case .array(let v) = self { v } else { nil } }
    var double: Double? { switch self { case .double(let v): v; case .int(let v): Double(v); default: nil } }
}
