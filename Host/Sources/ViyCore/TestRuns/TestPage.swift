import Foundation

/// `index.html`: a page without scripts and without anything from outside.
enum TestPage {
    private static func x(_ s: String) -> String { JUnit.x(s) }
    private static func link(_ path: String) -> String { x(path.split(separator: "/", omittingEmptySubsequences: false).map { String($0).addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? "" }.joined(separator: "/")) }
    private static func mark(_ o: TestOutcome) -> String {
        switch o { case .passed: "✓"; case .knownIssue: "✓"; case .unstable: "↻"; case .failed: "✗"; case .skipped: "–"; case .notRun: "○" }
    }

    static func html(_ r: TestReport) -> String {
        let rows = r.rows
        var body = "<header><p class=\"what\">\(x(r.package))</p><h1 class=\"\(r.state == .done && r.exitCode == 0 ? "good" : "bad")\">\(x(r.verdict.prefix(1).uppercased() + r.verdict.dropFirst()))</h1><p class=\"when\">\(x(date(r.began))) · \(spoken(r.seconds)) · ViyVM \(x(r.viy))</p></header>\n"
        if r.state == .running { body += "<p class=\"note\">This report was written while the tests ran. If they are over, viy test was ended before it could finish the report.</p>\n" }
        if let p = r.problem {
            let parts = p.split(separator: "\n", maxSplits: 1)
            body += "<section class=\"problem\"><p>\(x(String(parts[0])))</p>\(parts.count > 1 ? "<pre>\(x(String(parts[1])))</pre>" : "")<p><a href=\"files/build.txt\">Output of the build</a></p></section>\n"
        }
        for s in r.systems { if let p = s.problem { body += "<section class=\"problem\"><p><strong>\(x(s.name))</strong>: \(x(p))</p>\(s.log.map { "<p><a href=\"\(link($0))\">Output</a></p>" } ?? "")</section>\n" } }
        for n in r.notes + r.systems.flatMap({ s in s.notes.map { "\(s.name): \($0)" } }) { body += "<p class=\"note\">\(x(n))</p>\n" }
        if !rows.isEmpty { body += table(r, rows) + stories(r, rows) }
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="script-src 'none'; object-src 'none'; base-uri 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark">
        <title>\(x(r.package)): \(x(r.verdict))</title>
        <style>\(style)</style>
        </head>
        <body>
        \(body)</body>
        </html>

        """
    }

    // MARK: Tests against systems

    private static func table(_ r: TestReport, _ rows: [TestReport.Row]) -> String {
        func good(_ row: TestReport.Row) -> Bool { row.results.allSatisfy { $0?.outcome.isGood ?? true } }
        let mixed = rows.contains(where: good) && !rows.allSatisfy(good)
        var out = mixed ? "<p class=\"only\"><label><input type=\"checkbox\" id=\"only\"> Only tests that did not pass everywhere</label></p>\n" : ""
        out += "<div class=\"scroll\"><table>\n<thead><tr><th scope=\"col\">Test</th>"
        for s in r.systems {
            out += "<th scope=\"col\">\(x(s.title))<span>\(x(s.place))</span><span>\(x(s.summary))</span><span>\(spoken(s.seconds))\(s.log.map { " · <a href=\"\(link($0))\">output</a>" } ?? "")</span></th>"
        }
        out += "</tr></thead>\n"
        let targets = Set(rows.map(\.test.target)).count
        var at = 0
        while at < rows.count {
            let first = rows[at].test, end = rows[at...].firstIndex { $0.test.target != first.target || $0.test.suites != first.suites } ?? rows.count
            let part = rows[at..<end]
            // A test outside of suites belongs to its target.
            let name = ((targets > 1 || first.suites.isEmpty ? [first.target] : []) + first.suites).joined(separator: " › ")
            out += "<tbody\(part.allSatisfy(good) ? " class=\"fine\"" : "")><tr class=\"suite\"><th scope=\"rowgroup\" colspan=\"\(r.systems.count + 1)\">\(x(name))</th></tr>\n"
            for i in at..<end {
                let row = rows[i]
                out += "<tr\(good(row) ? " class=\"fine\"" : "")><th scope=\"row\">\(x(r.label(row.test, among: rows.map(\.test))))</th>"
                for (n, t) in row.results.enumerated() {
                    guard let t else { out += "<td class=\"none\"></td>"; continue }
                    let inside = "<b>\(mark(t.outcome))</b> \(t.outcome == .passed ? spoken(t.seconds ?? 0) : x(t.outcome.word) + (t.outcome == .skipped || t.outcome == .notRun ? "" : " <i>\(spoken(t.seconds ?? 0))</i>"))"
                    out += "<td class=\"\(t.outcome.rawValue)\">" + (hasStory(t) ? "<a href=\"#t\(i)-\(n)\">\(inside)</a>" : inside) + "</td>"
                }
                out += "</tr>\n"
            }
            out += "</tbody>\n"
            at = end
        }
        return out + "</table></div>\n"
    }

    // MARK: What there is to read about a test

    private static func hasStory(_ t: TestResult) -> Bool { t.outcome != .notRun && (t.outcome != .passed || t.attempts.contains { !$0.files.isEmpty }) }

    private static func stories(_ r: TestReport, _ rows: [TestReport.Row]) -> String {
        let order: [(TestOutcome, String)] = [(.failed, "Failed"), (.unstable, "Unstable: failed, and passed when they ran again"), (.knownIssue, "Known issues"), (.skipped, "Skipped"), (.passed, "Files of tests that passed")]
        var out = ""
        for (o, title) in order {
            // Once, under the worst that happened to it.
            let part = rows.enumerated().filter { _, row in order.first { w, _ in row.results.contains { $0?.outcome == w && hasStory($0!) } }?.0 == o }
            if part.isEmpty { continue }
            out += "<h2>\(title)</h2>\n"
            for (i, row) in part {
                out += "<article><h3>\(x((row.test.suites + [r.label(row.test, among: rows.map(\.test))]).joined(separator: " › ")))</h3>\n"
                for (n, t) in row.results.enumerated() { if let t, hasStory(t) { out += story(t, r.systems[n], "t\(i)-\(n)") } }
                out += "</article>\n"
            }
        }
        return out
    }

    private static func story(_ t: TestResult, _ s: SystemRun, _ id: String) -> String {
        var out = "<section id=\"\(id)\" class=\"story\"><h4><span class=\"\(t.outcome.rawValue)\"><b>\(mark(t.outcome))</b> \(x(t.outcome.word))</span> \(x(s.title)) <small>\(x(s.place))</small></h4>\n"
        if t.outcome == .skipped { return out + "<p>\(x(t.reason ?? "No reason was given."))</p></section>\n" }
        for (n, a) in t.attempts.enumerated() {
            if t.attempts.count > 1 { out += "<h5>Run \(n + 1): \(x(a.outcome.word))\(a.seconds.map { " after \(spoken($0))" } ?? "")</h5>\n" }
            for i in a.issues {
                out += "<div class=\"issue\"><p>\(i.isKnown ? "Known: " : "")\(x(i.text))</p>"
                if let v = i.arguments { out += "<p class=\"with\">with <code>\(x(v))</code></p>" }
                if !i.details.isEmpty { out += "<pre>\(x(i.details.joined(separator: "\n")))</pre>" }
                if let f = i.file { out += "<p class=\"place\"><code>\(x(f))\(i.line.map { ":\($0)" } ?? "")</code></p>" }
                out += "</div>\n"
            }
            let pictures = a.files.filter { $0.kind == .picture }, films = a.files.filter { $0.kind == .film }, others = a.files.filter { $0.kind == .other }
            func caption(_ f: TestFile) -> String { x(f.name) + (f.arguments.map { " <span>with \(x($0))</span>" } ?? "") }
            if !(pictures + films).isEmpty {
                out += "<div class=\"pictures\">"
                for f in pictures { out += "<figure><a href=\"\(link(f.path))\"><img src=\"\(link(f.path))\" alt=\"\(x(f.name))\" loading=\"lazy\"></a><figcaption>\(caption(f))</figcaption></figure>" }
                for f in films { out += "<figure><video src=\"\(link(f.path))\" controls preload=\"metadata\"></video><figcaption>\(caption(f))</figcaption></figure>" }
                out += "</div>\n"
            }
            if !others.isEmpty { out += "<ul class=\"files\">" + others.map { "<li><a href=\"\(link($0.path))\">\(caption($0))</a></li>" }.joined() + "</ul>\n" }
        }
        return out + "</section>\n"
    }

    private static func date(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = "d MMMM yyyy, HH:mm zzz"
        return f.string(from: d)
    }

    private static let style = """

    :root { --back: #fff; --text: #1d1d1f; --soft: #63636a; --line: #dcdce0; --part: #f5f5f7; --good: #1b7a3a; --bad: #c0271a; --warn: #8f5a00; --link: #0a5fc2; --bad-back: #fdf1ef; }
    @media (prefers-color-scheme: dark) { :root { --back: #1c1c1e; --text: #ececf0; --soft: #a0a0a8; --line: #3a3a3e; --part: #28282b; --good: #5fce83; --bad: #ff8276; --warn: #e6b04d; --link: #78b0ff; --bad-back: #38211f; } }
    * { box-sizing: border-box; }
    body { margin: 0 auto; max-width: 76rem; padding: 2rem 1.5rem 6rem; background: var(--back); color: var(--text); font: 15px/1.5 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }
    a { color: var(--link); text-decoration: none; } a:hover { text-decoration: underline; }
    a:focus-visible, input:focus-visible { outline: 2px solid var(--link); outline-offset: 2px; }
    code, pre { font: 13px/1.5 ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }
    pre { margin: .4rem 0; white-space: pre-wrap; overflow-wrap: anywhere; color: var(--soft); }
    header { margin-bottom: 1.5rem; } header p { margin: 0; color: var(--soft); } h1 { margin: 0; font-size: 1.75rem; line-height: 1.25; }
    h1.good, .passed b, .knownIssue b { color: var(--good); } h1.bad { color: var(--bad); }
    h2 { margin: 3rem 0 .5rem; font-size: 1.2rem; } h3 { margin: 0; font-size: 1rem; overflow-wrap: anywhere; } h4 { margin: 0 0 .4rem; font-size: .95rem; } h5 { margin: 1rem 0 .3rem; font-size: .85rem; color: var(--soft); }
    h4 small { color: var(--soft); font-weight: normal; font-size: inherit; } h4 > span { margin-right: .5rem; }
    .note, .problem { margin: 0 0 .75rem; padding: .6rem .9rem; border-radius: 6px; background: var(--part); } .problem { background: var(--bad-back); } .problem p { margin: 0; overflow-wrap: anywhere; }
    .only { margin: 1.5rem 0 .5rem; } .scroll { overflow-x: auto; }
    table { border-collapse: collapse; width: 100%; } th, td { padding: .4rem .9rem .4rem 0; text-align: left; vertical-align: top; border-bottom: 1px solid var(--line); }
    thead th { font-weight: 600; min-width: 9rem; vertical-align: bottom; } thead span { display: block; font-weight: normal; font-size: .85rem; color: var(--soft); }
    tbody th { font-weight: normal; overflow-wrap: anywhere; min-width: 12rem; } .suite th { padding-top: 1.1rem; font-weight: 600; }
    td { white-space: nowrap; font-variant-numeric: tabular-nums; } td i { font-style: normal; color: var(--soft); } td.passed, td.skipped, td.notRun { color: var(--soft); } td b { display: inline-block; width: 1.1em; }
    td.failed, td.failed a, .story .failed { color: var(--bad); font-weight: 600; } td.failed i { font-weight: normal; } td.unstable, td.unstable a, .story .unstable { color: var(--warn); } td a { color: inherit; text-decoration: underline; text-decoration-color: var(--line); text-underline-offset: 3px; }
    body:has(#only:checked) .fine { display: none; }
    article { margin: 1rem 0 2rem; padding-top: 1rem; border-top: 1px solid var(--line); } .story { margin: .75rem 0 0; padding: .75rem .9rem; border-radius: 6px; background: var(--part); scroll-margin-top: 3.5rem; } .story:target { outline: 2px solid var(--link); }
    .story p { margin: 0; white-space: pre-wrap; overflow-wrap: anywhere; } .issue { margin-bottom: .8rem; } .issue > p:first-child { font-weight: 500; } .issue .with, .issue .place { font-weight: normal; color: var(--soft); }
    .pictures { display: flex; flex-wrap: wrap; gap: 1rem; margin: .6rem 0; } figure { margin: 0; width: min(100%, 30rem); } figure img, figure video { display: block; width: 100%; border: 1px solid var(--line); border-radius: 4px; } figcaption { font-size: .85rem; color: var(--soft); overflow-wrap: anywhere; }
    .files { display: flex; flex-wrap: wrap; gap: .2rem 1.2rem; margin: .4rem 0 0; padding: 0; list-style: none; }
    @media print { .only { display: none; } .story { background: none; padding-left: 0; } }

    """
}
