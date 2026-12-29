import Foundation
import ViyProtocol

/// Tests of Swift Testing in a Swift package.
struct SwiftTests: TestTool {
    let swift: [String]

    private func common(_ t: TestTask) -> [String] { ["--package-path", t.package.path] + (t.settings.options ?? []) }

    /// The parts are the test products, or nil when one product holds all: see `TestRun` for why they run one by one.
    func prepare(_ t: TestTask) throws -> [String?] {
        t.tell(.building)
        let began = Date()
        guard let code = try t.stop.run(swift + ["build", "--build-tests"] + common(t), environment: t.environment, log: t.log), !t.stop.isStopped else { throw CancellationError() }
        guard code == 0 else { throw BuildErrors.error(code, t.log, t.package) }
        t.tell(.built(Date().timeIntervalSince(began)))
        let tests = try ask(t, ["test", "list", "--skip-build"]).split(separator: "\n").map(String.init).filter { $0.contains(".") && $0.contains("/") || $0.hasSuffix(")") }
        // Swift Testing writes a function with its brackets, XCTest a method without.
        let ours = tests.filter { $0.contains("(") && $0.contains(")") }, others = tests.count - ours.count
        if others > 0 { t.note("\(others) \(others == 1 ? "test" : "tests") of XCTest did not run: viy test runs tests of Swift Testing, which ViyTest is for.") }
        guard !ours.isEmpty else { throw ViyError(.badRequest, "There are no tests of Swift Testing in \(t.package.lastPathComponent).") }
        var targets: [String] = []
        for t in ours.map({ String($0.prefix { $0 != "." }) }) where !targets.contains(t) { targets.append(t) }
        let folder = URL(filePath: try ask(t, ["build", "--show-bin-path"]).trimmingCharacters(in: .whitespacesAndNewlines))
        return targets.allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: "\($0).xctest").path) } ? targets : [nil]
    }

    /// Standard output of a short command of `swift`.
    private func ask(_ t: TestTask, _ words: [String]) throws -> String {
        let answer = TestTask.temporary()
        defer { try? FileManager.default.removeItem(at: answer) }
        guard let code = try t.stop.run(["/bin/sh", "-c", "out=$1; shift; exec \"$@\" >\"$out\"", "sh", answer.path] + swift + words + common(t), environment: t.environment, log: t.log), !t.stop.isStopped else { throw CancellationError() }
        guard code == 0 else { throw BuildErrors.error(code, t.log, t.package, "swift \(words.prefix(2).joined(separator: " ")) failed") }
        return try String(contentsOf: answer, encoding: .utf8)
    }

    func run(_ t: TestTask, on system: SystemRun, _ part: String?, again: [TestResult]?, files: URL) throws -> TestOutput {
        let temporary = TestTask.temporary(), events = temporary.appending(path: "events"), turns = temporary.appending(path: "turns")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        for f in [events, turns] { try Data().write(to: f) }
        let before = try t.length

        let run = Locked(TestRun(package: t.package)), queue = DispatchQueue(label: "viy.test"), tell = t.tell, told = Locked(false)
        let tails = [
            try LineTail(events, queue) { line in
                switch run.with({ $0.event(line) }) {
                case .began?:
                    // Swift Testing says it twice, and of a target without fitting tests too.
                    let n = run.with { $0.count }
                    if n > 0, !told.with({ let was = $0; $0 = true; return was }) { tell(.tests(system, n)) }
                case .over(let id)?:
                    let (r, name) = run.with { r in let t = r.result(id); return (t, r.label(id)) }
                    tell(.over(system, r, label: name))
                default: break
                }
            },
            try LineTail(turns, queue) { line in run.with { _ = $0.turn(line) } },
            try LineTail(t.log, queue) { line in
                let text = String(decoding: line, as: UTF8.self)
                if text.hasPrefix("ViyTest: ") { tell(.line(system, String(text.dropFirst(9)))) }
            },
        ]
        var e = t.environment
        e[TestTurn.variable] = turns.path
        // Otherwise `swift test` keeps its output until the end when nobody looks at a terminal (seen with Swift 6.4).
        e["NSUnbufferedIO"] = "YES"
        let which = again.map { $0.flatMap { ["--filter", "^\(Self.escaped($0.id))$"] } }
            ?? (t.settings.filter ?? []).flatMap { ["--filter", $0] } + (t.settings.skip ?? []).flatMap { ["--skip", $0] }
        let words = swift + ["test", "--skip-build", "--disable-xctest"] + common(t) + (part.map { ["--test-product", $0] } ?? [])
            // Without this a second `swift test` of the same package waits until the first one ends.
            + (t.isAlone ? [] : ["--ignore-lock"])
            + ["--event-stream-version", "0", "--event-stream-output-path", events.path, "--attachments-path", files.path] + which
        let code = try t.stop.run(words, environment: e, log: t.log)
        queue.sync { tails.forEach { $0.finish() } }
        guard let code else { return TestOutput() }

        let r = run.with { $0 }, last = Self.lastWords(t.tail(from: before)), stopped = t.stop.isStopped
        var out = TestOutput(results: r.results(last: last, stopped: stopped))
        // Swift Testing said nothing more about it.
        if !stopped { for id in r.culprits { if let t = out.results.first(where: { $0.id == id }) { tell(.over(system, t, label: r.label(id))) } } }
        out.notes = r.loose.map { i in "Outside of a test: \(i.text)\(i.place.map { " (\($0))" } ?? "")" }
        if !r.ended, !stopped {
            out.problem = r.count == 0 ? "swift test ended with code \(code) before any test: \(last ?? "see the log")" : "The test process ended before all tests were over\(last.map { ": \($0)" } ?? ".")"
        } else if code != 0, !stopped, !out.results.contains(where: { $0.outcome == .failed }) {
            out.problem = r.loose.isEmpty ? "swift test ended with code \(code), but no test failed. See the log." : r.loose[0].text
        }
        let strange = r.images.subtracting([system.image]).sorted()
        if !strange.isEmpty {
            out.notes.append("Some tests used the image \(strange.joined(separator: ", ")), whatever system was asked for: they name it themselves. Write .vm(.fromEnvironment(default: \"\(strange[0])\")) there.")
        }
        return out
    }

    /// For the patterns of `--filter`.
    static func escaped(_ id: String) -> String { id.map { "\\^$.|?*+()[]{}".contains($0) ? "\\\($0)" : String($0) }.joined() }

    /// Why a process ended, as it said itself.
    static func lastWords(_ log: String) -> String? {
        let lines = log.split(whereSeparator: \.isNewline).map { BuildErrors.plain(String($0)).trimmingCharacters(in: .whitespaces) }
        if let l = lines.last(where: { $0.contains("Fatal error") || $0.contains("Precondition failed") || $0.contains("Assertion failed") }) { return l }
        guard let l = lines.last(where: { $0.hasPrefix("error: ") }) else { return nil }
        // It names the whole command line.
        if let r = l.range(of: "exited with unexpected signal code ") {
            let n = Int32(l[r.upperBound...].prefix { $0.isNumber }) ?? 0
            return "it was ended by signal \(n) (\(String(cString: strsignal(n))))"
        }
        return String(l.dropFirst(7).prefix(500))
    }
}

/// Why the tests do not build, without the command lines of the compiler.
enum BuildErrors {
    static func plain(_ s: String) -> String { s.replacing(#/\u{1B}\[[0-9;]*m/#, with: "") }

    static func lines(_ log: String, _ package: URL) -> [String] {
        var out: [String] = []
        for l in log.split(whereSeparator: \.isNewline).map({ plain(String($0)) }) {
            guard let m = l.firstMatch(of: #/^(/.+?:\d+:\d+): error: (.+)$/#) else { continue }
            let text = "\(m.1): \(m.2)".replacingOccurrences(of: package.path + "/", with: "")
            if !out.contains(text) { out.append(text) }
        }
        if out.isEmpty { out = log.split(whereSeparator: \.isNewline).map { plain(String($0)) }.filter { $0.hasPrefix("error: ") }.map { String($0.dropFirst(7).prefix(500)) } }
        return out
    }

    static func error(_ code: Int32, _ log: URL, _ package: URL, _ what: String = "The tests do not build") -> ViyError {
        if code == 127 { return ViyError(.internalError, "Swift was not found. Install Xcode or the Command Line Tools.") }
        let l = lines((try? String(contentsOf: log, encoding: .utf8)) ?? "", package)
        return ViyError(.badRequest, ([what + (l.isEmpty ? "; see \(log.lastPathComponent)." : ":")] + l.prefix(20)).joined(separator: "\n"))
    }
}
