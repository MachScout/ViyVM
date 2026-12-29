import Foundation
import ViyProtocol

/// Tests of pytest in a folder. They leave their files in the folder that VIY_TEST_REPORT names, and the JUnit file of pytest says whose
/// each one is: a property `attachment` of the test, with the path from that folder.
struct PythonTests: TestTool {
    let python: [String]

    /// Whether a file with this name shows that a folder is one of pytest: its settings, or what it would look into by itself.
    static func isSign(_ name: String) -> Bool {
        ["conftest.py", "pytest.ini", "pyproject.toml"].contains(name) || name.hasSuffix("_test.py") || name.hasPrefix("test_") && name.hasSuffix(".py")
    }

    /// A shell starts what it runs in the background with SIGINT ignored, and Python then leaves it so: a stop would end the tests without
    /// their teardown and without a report.
    private static let start = "import runpy, signal; signal.signal(signal.SIGINT, signal.default_int_handler); runpy.run_module('pytest', run_name='__main__', alter_sys=True)"

    func prepare(_ t: TestTask) throws -> [String?] {
        guard let code = try t.stop.run(python + ["-m", "pytest", "--version"], environment: t.environment, log: t.log, in: t.package), !t.stop.isStopped else { throw CancellationError() }
        if code == 127 { throw ViyError(.badRequest, "Python was not found. Install it, or activate the environment that has it.") }
        let said = t.tail(from: 0)
        if said.contains("No module named pytest") { throw ViyError(.badRequest, "This python3 has no pytest. Install it with python3 -m pip install pytest, or activate the environment that has it.") }
        guard code == 0 else { throw ViyError(.badRequest, "pytest does not start: \(PytestRun.lastWords(said, code))") }
        return [nil]
    }

    func run(_ t: TestTask, on system: SystemRun, _ part: String?, again: [TestResult]?, files: URL) throws -> TestOutput {
        let temporary = TestTask.temporary(), junit = temporary.appending(path: "junit.xml")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        var t = t
        t.environment["VIY_TEST_REPORT"] = files.path
        // Otherwise the name of a test comes only with its result, and is lost in a crash.
        t.environment["PYTHONUNBUFFERED"] = "1"
        // Names are told from here, whatever folder above has the settings of pytest. It follows links, and Foundation leaves /tmp as it is.
        let package = realpath(t.package.path, nil).map { p in defer { free(p) }; return URL(filePath: String(cString: p)) } ?? t.package
        let common = ["--rootdir=\(package.path)"] + (t.settings.options ?? [])
        let which = again?.map(\.id) ?? Self.expression(t.settings).map { ["-k", $0] } ?? []
        guard let ids = try again?.map(\.id) ?? collect(t, common + which, temporary.appending(path: "list")) else { return TestOutput() }
        if again == nil, !ids.isEmpty { t.tell(.tests(system, ids.count)) }

        let before = try t.length, run = Locked(PytestRun(ids, package: package, files: files)), queue = DispatchQueue(label: "viy.test"), tell = t.tell
        let tail = try LineTail(t.log, queue) { line in
            let text = String(decoding: line, as: UTF8.self)
            if text.hasPrefix("viytest: ") { return tell(.line(system, String(text.dropFirst(9)))) }
            // The message of a failure comes with the JUnit file.
            if let r = run.with({ $0.line(text) }) { tell(.over(system, r, label: PytestRun.label(r))) }
        }
        // With two -v pytest writes the name of each test, and leaves nothing out of its messages. The old kind of JUnit has files and lines.
        let words = python + ["-c", Self.start, "-vv"] + common + ["-o", "junit_family=xunit1", "-o", "junit_duration_report=call", "--junitxml=\(junit.path)"] + which
        let code = try t.stop.run(words, environment: t.environment, log: t.log, in: t.package)
        queue.sync { tail.finish() }
        guard let code else { return TestOutput() }

        let r = run.with { $0 }, stopped = t.stop.isStopped, last = PytestRun.lastWords(t.tail(from: before), code), whole = (try? Data(contentsOf: junit)).flatMap(r.junit)
        var out = TestOutput(results: r.results(whole, last: last, stopped: stopped))
        for x in out.results where !stopped && x.outcome != .notRun && (x.outcome == .failed || r.outcomes[x.id] == nil) { tell(.over(system, x, label: PytestRun.label(x))) }
        if stopped { return out }
        if whole == nil || out.results.contains(where: { $0.outcome == .notRun }) {
            out.problem = "pytest ended before all tests were over: \(last)"
        } else if code != 0, code != 5, !out.results.contains(where: { $0.outcome == .failed }) {
            out.problem = "No test failed, but \(last)"
        }
        return out
    }

    /// Node IDs of the tests that will run; nil when there are none, or when it was stopped. Nothing else tells of tests that had no turn.
    private func collect(_ t: TestTask, _ words: [String], _ list: URL) throws -> [String]? {
        guard let code = try t.stop.run(python + ["-m", "pytest", "--collect-only", "--verbosity=-1"] + words, environment: t.environment, log: list, in: t.package), !t.stop.isStopped else { return nil }
        let data = (try? Data(contentsOf: list)) ?? Data(), text = String(decoding: data, as: UTF8.self)
        // No tests, which is told elsewhere.
        if code == 5 { return nil }
        guard code == 0 else {
            if let f = try? FileHandle(forWritingTo: t.log) { _ = try? f.seekToEnd(); try? f.write(contentsOf: data) }
            throw ViyError(.badRequest, "pytest can't read the tests:\n" + PytestRun.errors(text, code).joined(separator: "\n"))
        }
        return PytestRun.ids(text)
    }

    /// For `-k`, which wants all in one expression.
    static func expression(_ s: TestSettings) -> String? {
        func any(_ l: [String]?) -> String? { (l ?? []).isEmpty ? nil : "(" + l!.map { "(\($0))" }.joined(separator: " or ") + ")" }
        let parts = [any(s.filter), any(s.skip).map { "not \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " and ")
    }
}

/// One run of pytest, put together from its JUnit file and its output. pytest writes the file when all is over, so after a crash the output
/// is all there is: with `-vv` a line begins with the name of a test before it runs, and its result follows. Seen with pytest 8.4 and 9.2.
struct PytestRun {
    /// `tests/test_login.py::TestLogin::test_opens[uk]`, in its parts.
    struct Name {
        var id: String, file: String, module: String, suites: [String], name: String

        /// The same rule by which pytest makes `classname` and `name` for JUnit.
        init(_ id: String) {
            let bracket = id.firstIndex(of: "[") ?? id.endIndex, parts = id[..<bracket].components(separatedBy: "::")
            self.id = id; file = parts[0]; module = Self.module(file)
            suites = Array(parts.dropFirst().dropLast()); name = (parts.count > 1 ? parts.last! : module) + id[bracket...]
        }
        static func module(_ file: String) -> String { (file.hasSuffix(".py") ? String(file.dropLast(3)) : file).replacingOccurrences(of: "/", with: ".") }
        var junit: [String] { [([module] + suites).joined(separator: "."), name] }
    }
    private let names: [Name], known: Set<String>, package: URL, files: URL
    /// From the output.
    private(set) var outcomes: [String: TestOutcome] = [:]
    /// The test that runs now.
    private var current: String?

    init(_ ids: [String], package: URL, files: URL) { names = ids.map(Name.init); known = Set(ids); self.package = package; self.files = files }

    static func label(_ r: TestResult) -> String { (r.suites + [r.name]).joined(separator: " › ") }

    // MARK: Output

    static func ids(_ list: String) -> [String] {
        // Behind the empty line come numbers and warnings.
        let lines = list.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).drop { !$0.contains("::") }
        return lines.prefix { !$0.isEmpty }.filter { $0.contains("::") }
    }

    /// Takes a line of the output; gives a test that is over. With `-s`, and when a test writes something, its result is on a line of its own.
    mutating func line(_ line: String) -> TestResult? {
        var rest = Substring(line)
        // Names may have spaces, so the longest that fits.
        if let end = line.indices.last(where: { line[$0] == " " && known.contains(String(line[..<$0])) }) { current = String(line[..<end]); rest = line[line.index(after: end)...] }
        guard let id = current, let m = rest.prefixMatch(of: #/(PASSED|XPASS|XFAIL|FAILED|ERROR|SKIPPED)(?: \((.*?)\))?\s*(?:\[ *\d+%\]\s*)?$/#) else { return nil }
        let o: TestOutcome = switch m.1 { case "PASSED", "XPASS": .passed; case "XFAIL": .knownIssue; case "SKIPPED": .skipped; default: .failed }
        // A test can pass and then fail in its teardown; one that failed in both is told once.
        if outcomes[id] == .failed { return nil }
        outcomes[id] = o
        return result(Name(id), o, reason: o == .skipped ? m.2.map(String.init) : nil)
    }

    /// Why pytest ended, as it said itself.
    static func lastWords(_ log: String, _ code: Int32) -> String {
        let lines = log.split(whereSeparator: \.isNewline).map { BuildErrors.plain(String($0)).trimmingCharacters(in: .whitespaces) }
        if let l = lines.last(where: { $0.contains("Fatal Python error: ") }) { return String(l[l.range(of: "Fatal Python error: ")!.lowerBound...]) }
        if code > 128 { return "it was ended by signal \(code - 128) (\(String(cString: strsignal(code - 128))))" }
        if let l = lines.last(where: { $0.hasPrefix("ERROR: ") || $0.hasPrefix("!!!") || $0.hasPrefix("INTERNALERROR> ") }) {
            return String(l.replacing(#/^(ERROR: |INTERNALERROR> )/#, with: "").trimmingCharacters(in: ["!", " "]).prefix(500))
        }
        return "it ended with code \(code). See the log."
    }

    /// Why it could not read the tests.
    static func errors(_ list: String, _ code: Int32) -> [String] {
        var out: [String] = []
        for l in list.split(whereSeparator: \.isNewline).map({ BuildErrors.plain(String($0)) }) where l.hasPrefix("E  ") || l.hasPrefix("ERROR ") || l.hasPrefix("ERROR: ") {
            let text = l.replacing(#/^(E|ERROR:?)\s+/#, with: "")
            if !out.contains(text) { out.append(text) }
        }
        return out.isEmpty ? [lastWords(list, code)] : Array(out.prefix(20))
    }

    // MARK: Results

    private func result(_ n: Name, _ o: TestOutcome, file: String? = nil, line: Int? = nil, reason: String? = nil, seconds: Double? = nil, issues: [TestIssue] = [], files: [TestFile] = []) -> TestResult {
        TestResult(id: n.id, target: n.module, suites: n.suites, name: n.name, file: file ?? n.file, line: line, outcome: o, reason: reason, seconds: seconds,
                   attempts: o == .notRun ? [] : [TestAttempt(outcome: o, seconds: seconds, issues: issues, files: files)])
    }

    /// All tests that were to run. Without a JUnit file, what the output told of them; `last` is why the process ended.
    func results(_ junit: [TestResult]?, last: String, stopped: Bool) -> [TestResult] {
        if let junit {
            let there = Dictionary(junit.map { ($0.id, $0) }) { a, _ in a }
            return names.map { there[$0.id] ?? result($0, .notRun) } + junit.filter { !known.contains($0.id) }
        }
        return names.map { n in
            if let o = outcomes[n.id] {
                return result(n, o, issues: o == .failed ? [TestIssue(text: "The test failed. The process ended before pytest told why.", file: n.file)] : o == .knownIssue ? [TestIssue(text: "Expected to fail", isKnown: true)] : [])
            }
            // A test that was stopped by a person did not fail.
            return n.id == current && !stopped ? result(n, .failed, issues: [TestIssue(text: "The test process ended while this test ran.", details: [last], file: n.file)]) : result(n, .notRun)
        }
    }

    /// Reads a JUnit file of pytest; nil when it is none.
    func junit(_ data: Data) -> [TestResult]? {
        guard let doc = try? XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever), let cases = try? doc.nodes(forXPath: "//testcase") else { return nil }
        let ids = Dictionary(names.map { ($0.junit, $0) }) { a, _ in a }
        var out: [TestResult] = []
        for case let c as XMLElement in cases {
            func text(_ e: XMLElement, _ name: String) -> String? { e.attribute(forName: name)?.stringValue }
            let file = text(c, "file"), about = [text(c, "classname") ?? "", text(c, "name") ?? ""]
            let name = ids[about] ?? {
                // One that was not told before, for example because a plugin made it.
                let module = file.map(Name.module) ?? about[0], around = about[0].hasPrefix(module + ".") ? about[0].dropFirst(module.count + 1).components(separatedBy: ".") : []
                return Name(([file ?? about[0]] + around + [about[1]]).joined(separator: "::"))
            }()
            // pytest counts them from 0.
            let line = text(c, "line").flatMap(Int.init).map { $0 + 1 }
            var issues: [TestIssue] = [], reason: String?, outcome = TestOutcome.passed
            for case let e as XMLElement in c.children ?? [] {
                let message = text(e, "message") ?? ""
                switch e.name {
                case "failure", "error": issues.append(issue(message, e.stringValue ?? "", file ?? name.file, line)); outcome = .failed
                case "skipped" where text(e, "type") == "pytest.xfail":
                    issues.append(TestIssue(text: message.isEmpty ? "Expected to fail" : message, file: file, line: line, isKnown: true)); outcome = .knownIssue
                case "skipped": reason = message.isEmpty ? nil : message; outcome = .skipped
                default: break
                }
            }
            let there = c.elements(forName: "properties").flatMap { $0.elements(forName: "property") }.filter { text($0, "name") == "attachment" }.compactMap { text($0, "value") }.compactMap(attachment)
            let r = result(name, outcome, file: file, line: line, reason: reason, seconds: outcome == .skipped ? nil : text(c, "time").flatMap(Double.init), issues: issues, files: there)
            // A test that failed in its body and in its teardown is there twice.
            guard let i = out.firstIndex(where: { $0.id == r.id }) else { out.append(r); continue }
            out[i].attempts[0].issues += issues
            for f in there where !out[i].attempts[0].files.contains(f) { out[i].attempts[0].files.append(f) }
            if outcome == .failed { out[i].outcome = .failed; out[i].attempts[0].outcome = .failed }
        }
        return out
    }

    /// The message, what pytest shows of the code, and the last line of it that is in the folder of the tests.
    private func issue(_ message: String, _ body: String, _ file: String, _ line: Int?) -> TestIssue {
        let body = body.replacingOccurrences(of: package.path + "/", with: ""), at = body.split(separator: "\n").compactMap { $0.prefixMatch(of: #/([^\s>:][^:]*\.py):(\d+): /#) }
            .last { !$0.1.hasPrefix("E ") && !$0.1.hasPrefix("/") && !$0.1.hasPrefix("..") && !$0.1.contains("site-packages/") }
        func short(_ s: String, _ n: Int) -> String { s.count > n ? s.prefix(n) + "\n… The rest is in the log." : s }
        return TestIssue(text: message.isEmpty ? "The test failed." : short(message, 2000), details: body.isEmpty || body == message ? [] : [short(body, 8000)], file: at.map { String($0.1) } ?? file, line: at.flatMap { Int($0.2) } ?? line)
    }

    /// Only a file in the folder that the tests were given: the report goes to other people.
    private func attachment(_ path: String) -> TestFile? {
        let root = files.resolvingSymlinksInPath().path + "/", file = files.appending(path: path).resolvingSymlinksInPath()
        guard !path.hasPrefix("/"), file.path.hasPrefix(root), (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return TestFile(name: (path as NSString).lastPathComponent, path: file.path)
    }
}
