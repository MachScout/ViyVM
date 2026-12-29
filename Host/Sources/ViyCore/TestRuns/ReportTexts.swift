import Foundation

/// `junit.xml`, as CI systems read it. The system is a part of the class, because they tell tests apart by class and name.
enum JUnit {
    static func xml(_ r: TestReport) -> String {
        var out = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<testsuites name=\"\(x(r.package))\" time=\"\(time(r.seconds))\">"]
        for s in r.systems {
            // A system without its results must not look green.
            let problem = s.problem ?? (s.tests.isEmpty ? r.problem ?? "No test ran." : nil)
            let errors = s.count(.notRun) + (problem != nil ? 1 : 0)
            out.append("  <testsuite name=\"\(x(s.system))\"\(s.mac.map { " hostname=\"\(x($0))\"" } ?? "") tests=\"\(s.tests.count + (problem != nil ? 1 : 0))\" failures=\"\(s.count(.failed))\" errors=\"\(errors)\" skipped=\"\(s.count(.skipped))\" time=\"\(time(s.seconds))\" timestamp=\"\(r.began.ISO8601Format())\">")
            if let problem { out.append("    <testcase classname=\"\(x(s.system))\" name=\"the whole run\"><error message=\"\(x(first(problem)))\">\(x(problem))</error></testcase>") }
            for t in s.tests {
                let place = t.file.map { " file=\"\(x($0))\"" + (t.line.map { " line=\"\($0)\"" } ?? "") } ?? ""
                let head = "    <testcase classname=\"\(x(([s.system, t.target] + t.suites).joined(separator: ".")))\" name=\"\(x(r.label(t, among: s.tests)))\" time=\"\(time(t.seconds ?? 0))\"\(place)"
                let inside = body(t)
                out.append(inside.isEmpty ? head + "/>" : head + ">\n" + inside.map { "      \($0)\n" }.joined() + "    </testcase>")
            }
            out.append("  </testsuite>")
        }
        if r.systems.isEmpty { out.append("  <testsuite name=\"\(x(r.package))\" tests=\"1\" errors=\"1\"><testcase classname=\"\(x(r.package))\" name=\"the whole run\"><error message=\"\(x(first(r.problem ?? "Nothing ran.")))\">\(x(r.problem ?? "Nothing ran."))</error></testcase></testsuite>") }
        return (out + ["</testsuites>"]).joined(separator: "\n") + "\n"
    }

    private static func body(_ t: TestResult) -> [String] {
        switch t.outcome {
        case .passed: return []
        case .skipped: return ["<skipped message=\"\(x(t.reason ?? ""))\"/>"]
        case .notRun: return ["<error message=\"It had no turn before the run ended.\"/>"]
        case .knownIssue: return ["<system-out>\(x(t.attempts.flatMap(\.issues).map { "known issue: " + text($0) }.joined(separator: "\n")))</system-out>"]
        case .failed: return issues(t.attempts.last { $0.outcome == .failed }, "failure")
        // The name that Maven gave it; those who do not know it see a test that passed.
        case .unstable: return issues(t.attempts.first { $0.outcome == .failed }, "flakyFailure")
        }
    }
    private static func issues(_ a: TestAttempt?, _ tag: String) -> [String] {
        let files = a?.files.map(\.path) ?? []
        return (a?.issues.filter { !$0.isKnown } ?? []).enumerated().map { n, i in
            "<\(tag) message=\"\(x(first(i.text)))\">\(x(text(i) + (n == 0 && !files.isEmpty ? "\n\n" + files.joined(separator: "\n") : "")))</\(tag)>"
        }
    }

    static func text(_ i: TestIssue) -> String { ([i.text] + (i.arguments.map { ["with \($0)"] } ?? []) + i.details + (i.file.map { ["\($0)\(i.line.map { ":\($0)" } ?? "")"] } ?? [])).joined(separator: "\n") }
    static func first(_ s: String) -> String { s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s }
    private static func time(_ s: Double) -> String { String(format: "%.3f", s) }
    /// Characters that XML does not allow at all would make the whole file unreadable.
    static func x(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        // Scalar by scalar: a quote with an accent after it is one Character, which a search for the quote does not find.
        for u in s.unicodeScalars {
            switch u {
            case "&": out.append(contentsOf: "&amp;".unicodeScalars)
            case "<": out.append(contentsOf: "&lt;".unicodeScalars)
            case ">": out.append(contentsOf: "&gt;".unicodeScalars)
            case "\"": out.append(contentsOf: "&quot;".unicodeScalars)
            case _ where u.value >= 32 && u.value != 0xFFFE && u.value != 0xFFFF || [9, 10, 13].contains(u.value): out.append(u)
            default: break
            }
        }
        return String(out)
    }
}

/// `summary.md`: for the page of a CI job.
enum TestSummary {
    static func markdown(_ r: TestReport) -> String {
        var out = ["## \(md(r.package)): \(r.verdict)", ""]
        if let p = r.problem { out += ["```", p.replacingOccurrences(of: "```", with: "'''"), "```", ""] }
        if !r.systems.isEmpty, r.problem == nil {
            let shown = TestOutcome.allCases.filter { o in [.passed, .failed].contains(o) || r.count(o) > 0 }
            out.append("| System | " + shown.map { $0.word.prefix(1).uppercased() + $0.word.dropFirst() }.joined(separator: " | ") + " | Time |")
            out.append("|---|" + shown.map { _ in "---:|" }.joined() + "---:|")
            for s in r.systems { out.append("| \(md(s.name)) | " + shown.map { "\(s.count($0))" }.joined(separator: " | ") + " | \(spoken(s.seconds)) |") }
            out.append("")
        }
        for s in r.systems { if let p = s.problem { out += ["**\(md(s.name))**: \(md(p))", ""] } }
        for (o, title) in [(TestOutcome.failed, "Failed"), (.unstable, "Unstable: failed, then passed")] {
            let all = r.rows.flatMap { row in row.results.enumerated().compactMap { i, t in t?.outcome == o ? (r.systems[i], t!) : nil } }
            if all.isEmpty { continue }
            out += ["### \(title)", ""]
            // The page of a job takes 1 MiB, and nobody reads more here.
            for (s, t) in all.prefix(50) {
                out.append("- **\(md((t.suites + [r.label(t, among: s.tests)]).joined(separator: " › ")))**, \(md(s.name))")
                for i in (t.attempts.last { $0.outcome == .failed }?.issues.filter { !$0.isKnown } ?? []).prefix(5) {
                    out.append("  - \(md(String(JUnit.first(i.text).prefix(300))))\(i.arguments.map { " (with \(md($0)))" } ?? "")\(i.place.map { ", \(md($0))" } ?? "")")
                }
            }
            if all.count > 50 { out.append("- and \(all.count - 50) more in `index.html`") }
            out.append("")
        }
        for n in r.notes + r.systems.flatMap({ s in s.notes.map { "\(s.name): \($0)" } }) { out += [md(n), ""] }
        return out.joined(separator: "\n")
    }

    /// Texts of tests must not become markup.
    static func md(_ s: String) -> String { s.map { c in "\\`*_{}[]<>|#~".contains(c) ? "\\\(c)" : c.isNewline ? " " : String(c) }.joined() }
}

extension TestReport {
    /// The first thing to read.
    public var verdict: String {
        if state == .running { return "not finished" }
        if state == .stopped { return "stopped" + (count(.failed) > 0 ? ", \(count(.failed)) failed" : "") }
        if problem != nil { return "could not run" }
        let failed = Set(systems.flatMap { $0.tests.filter { $0.outcome == .failed }.map(\.id) }).count
        if failed > 0 {
            let on = systems.filter { $0.count(.failed) > 0 }.count
            return "\(failed) \(failed == 1 ? "test" : "tests") failed" + (systems.count > 1 ? on == systems.count ? " on all systems" : " on \(on) of \(systems.count) systems" : "")
        }
        if exitCode != 0 { return "not everything ran" }
        let unstable = Set(systems.flatMap { $0.tests.filter { $0.outcome == .unstable }.map(\.id) }).count
        return unstable > 0 ? "passed, \(unstable) unstable" : "passed"
    }
}
