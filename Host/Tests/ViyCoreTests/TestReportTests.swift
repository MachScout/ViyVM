import Foundation
import Testing
@testable import ViyCore
import ViyProtocol

private func result(_ name: String, _ outcome: TestOutcome, _ attempts: [TestAttempt]? = nil, line: Int = 1) -> TestResult {
    TestResult(id: "UI.Suite/\(name)/A.swift:\(line):2", target: "UI", suites: ["Suite"], name: name, file: "Tests/UI/A.swift", line: line, outcome: outcome, reason: outcome == .skipped ? "not <here>" : nil, seconds: 1.5,
               attempts: attempts ?? (outcome == .notRun ? [] : [TestAttempt(outcome: outcome, seconds: 1.5)]))
}
private func report() -> TestReport {
    var r = TestReport(package: "UITests", viy: "0.2.0", began: Date(timeIntervalSince1970: 1_800_000_000)), a = SystemRun(image: "ventura-ax", os: "13.6"), b = SystemRun(image: "tahoe-ax", os: "26.2")
    let bad = TestAttempt(outcome: .failed, seconds: 2, machine: "test-1", issues: [TestIssue(text: "button <b>\"Save\"</b> & | `x`\u{1} did not come\nin 10 s", details: ["a → 1"], arguments: "\"uk\"", file: "Tests/UI/A.swift", line: 12)],
                          files: [TestFile(name: "what? 100%.png", path: "files/tahoe-ax/1/what- 100-.png"), TestFile(name: "film.mp4", path: "files/tahoe-ax/1/film.mp4"), TestFile(name: "state.txt", path: "files/tahoe-ax/1/state.txt")])
    a.tests = [result("saves()", .passed), result("later()", .skipped, line: 2), result("prints()", .passed, line: 3)]; a.seconds = 65; a.log = "files/ventura-ax/log.txt"
    b.tests = [result("saves()", .failed, [bad, bad]), result("later()", .passed, line: 2), result("prints()", .unstable, [bad, TestAttempt(outcome: .passed, seconds: 1)], line: 3)]
    r.systems = [a, b]; r.state = .done; r.seconds = 130
    return r
}

@Suite struct TestReportTests {
    @Test func codesOfTheEnd() {
        var r = report()
        #expect(r.exitCode == 1 && r.verdict == "1 test failed on 1 of 2 systems")
        r.systems[1].tests[0].outcome = .passed
        #expect(r.exitCode == 0 && r.verdict == "passed, 1 unstable")
        r.systems[0].tests.append(result("late()", .notRun, line: 9))
        #expect(r.exitCode == 2 && r.verdict == "not everything ran")
        r.systems[0].tests.removeLast(); r.systems[0].problem = "why"
        #expect(r.exitCode == 2)
        r.systems = []; r.problem = "The tests do not build"
        #expect(r.exitCode == 2 && r.verdict == "could not run")
    }

    @Test func aTestThatPassesLaterIsUnstable() {
        var s = SystemRun(image: "a")
        s.add([result("a()", .failed, line: 1), result("b()", .failed, line: 2), result("c()", .notRun, line: 3), result("d()", .notRun, line: 4)])
        s.add([result("a()", .passed, line: 1), result("b()", .failed, line: 2), result("c()", .passed, line: 3), result("d()", .notRun, line: 4)])
        #expect(s.tests.map(\.outcome) == [.unstable, .failed, .passed, .notRun] && s.tests.map(\.attempts.count) == [2, 2, 1, 0])
        s.add([result("b()", .passed, line: 2)])
        #expect(s.tests[1].outcome == .unstable && s.summary == "1 passed, 2 unstable, 1 not run")
    }

    @Test func thePageNeedsNothingFromOutside() throws {
        let html = TestPage.html(report())
        #expect(!html.contains("http:") && !html.contains("https:") && !html.contains("<script") && !html.contains("url(") && !html.contains("<b>\"Save\""))
        #expect(html.contains("button &lt;b&gt;&quot;Save&quot;&lt;/b&gt; &amp;") && html.contains("not &lt;here&gt;"))
        #expect(html.contains("src=\"files/tahoe-ax/1/what-%20100-.png\"") && html.contains("<video src=\"files/tahoe-ax/1/film.mp4\"") && html.contains("prefers-color-scheme: dark"))
        // Everything that the table links to is there, once.
        let to = html.matches(of: #/href="#([^"]+)"/#).map { String($0.1) }
        #expect(to.count == 3 && Set(to).count == 3 && to.allSatisfy { html.components(separatedBy: "id=\"\($0)\"").count == 2 })
        let table = try #require(html.range(of: "<table>")), stories = try #require(html.range(of: "<h2>Failed</h2>"))
        #expect(table.lowerBound < stories.lowerBound)
    }

    @Test func junitIsGoodXML() throws {
        let doc = try XMLDocument(xmlString: JUnit.xml(report())), suites = try doc.nodes(forXPath: "/testsuites/testsuite")
        #expect(try suites.count == 2 && doc.nodes(forXPath: "//testcase").count == 6)
        #expect(try doc.nodes(forXPath: "//failure").count == 1 && doc.nodes(forXPath: "//flakyFailure").count == 1 && doc.nodes(forXPath: "//skipped").count == 1)
        let names = try doc.nodes(forXPath: "//testcase").map { n in ["classname", "name"].map { (n as? XMLElement)?.attribute(forName: $0)?.stringValue ?? "" } }
        #expect(Set(names).count == 6 && names[0] == ["macOS 13.6 (ventura-ax).UI.Suite", "saves()"])
        #expect(try doc.nodes(forXPath: "//failure").first?.stringValue?.contains("files/tahoe-ax/1/state.txt") == true)
        var broken = TestReport(package: "P", viy: "1", began: Date()); broken.problem = "The tests do not build:\nx & y"; broken.state = .done
        #expect(try XMLDocument(xmlString: JUnit.xml(broken)).nodes(forXPath: "//error").count == 1)
        broken.systems = [SystemRun(image: "a")]
        #expect(try XMLDocument(xmlString: JUnit.xml(broken)).nodes(forXPath: "//error").count == 1)
    }

    /// Swift takes a quote and an accent after it for one Character.
    @Test func aQuoteWithAnAccentIsAQuote() {
        #expect(JUnit.x("a\"\u{301} onerror=\"\u{301}x <\u{338}b") == "a&quot;\u{301} onerror=&quot;\u{301}x &lt;\u{338}b")
        #expect(TestPage.html(report()).contains("script-src 'none'"))
    }

    @Test func theMacIsShown() throws {
        var r = report(); r.systems[0].mac = "here"; r.systems[1].mac = "studio"
        #expect(r.systems.map(\.name) == ["macOS 13.6 (ventura-ax on this Mac)", "macOS 26.2 (tahoe-ax on studio)"] && r.systems[1].key == "studio-tahoe-ax")
        #expect(TestSummary.markdown(r).contains("tahoe-ax on studio") && TestPage.html(r).contains("tahoe-ax on studio"))
        // The names of the tests stay the same when another Mac takes them.
        let doc = try XMLDocument(xmlString: JUnit.xml(r)), plain = try XMLDocument(xmlString: JUnit.xml(report()))
        #expect(try doc.nodes(forXPath: "//testsuite/@hostname").map(\.stringValue) == ["here", "studio"])
        #expect(try doc.nodes(forXPath: "//testcase/@classname").map(\.stringValue) == plain.nodes(forXPath: "//testcase/@classname").map(\.stringValue))
    }

    @Test func theSummaryIsShortAndNoMarkup() {
        let md = TestSummary.markdown(report())
        #expect(md.hasPrefix("## UITests: 1 test failed on 1 of 2 systems") && md.contains("| macOS 13.6 (ventura-ax) | 2 | 0 | 0 | 1 | 1 min 5 s |"))
        #expect(md.contains("button \\<b\\>\"Save\"\\</b\\> & \\| \\`x\\`") && md.contains("A.swift:12") && md.contains("### Unstable"))
        var many = report()
        many.systems[1].tests = (0..<200).map { result("t\($0)()", .failed, [TestAttempt(outcome: .failed, issues: [TestIssue(text: "x")])], line: $0) }
        #expect(TestSummary.markdown(many).contains("and 150 more"))
    }

    @Test func theFileCanBeReadAgain() throws {
        let r = report()
        #expect(try TestReport.decoder.decode(TestReport.self, from: r.json) == r)
    }

    @Test(arguments: [("a: b/c \"d\" <e>?.txt", "a- b-c -d- -e--.txt"), (".hidden", "file.hidden"), ("", "file"), ("Grüße 1.png", "Grüße 1.png"), ("a\nb", "a-b")])
    func namesOfFiles(name: String, clean: String) { #expect(Attachments.clean(name) == clean) }

    @Test(arguments: [(0.0, "0 s"), (0.56, "0.6 s"), (9.0, "9.0 s"), (59.4, "59 s"), (192, "3 min 12 s"), (3700, "1 h 1 min")])
    func times(seconds: Double, text: String) { #expect(spoken(seconds) == text) }

    @Test func aFolderOfSomebodyElseIsLeftAlone() throws {
        let out = FileManager.default.temporaryDirectory.appending(path: "out-\(UUID().uuidString)"), fm = FileManager.default
        defer { try? fm.removeItem(at: out) }
        try fm.createDirectory(at: out.appending(path: "files"), withIntermediateDirectories: true)
        #expect(code { try ReportFolder.prepare(out) } == .badRequest)
        try fm.removeItem(at: out.appending(path: "files"))
        try Data("mine".utf8).write(to: out.appending(path: "notes.txt"))
        try ReportFolder.prepare(out); try ReportFolder.write(report(), to: out)
        try Data().write(to: out.appending(path: "files/old.png"))
        try ReportFolder.prepare(out)
        #expect(try Set(fm.contentsOfDirectory(atPath: out.path)) == ["notes.txt", "files"] && fm.contentsOfDirectory(atPath: out.appending(path: "files").path).isEmpty)
    }
}

/// `viy test` as a whole, with a script in the place of `swift`.
@Suite struct TestRunnerTests {
    private final class Setup {
        let folder = FileManager.default.temporaryDirectory.appending(path: "runner-\(UUID().uuidString)").resolvingSymlinksInPath(), home = TestHome(), stop = TestStop(), news = Locked([TestNews]())
        var settings = TestSettings(), environment = ["PATH": "/usr/bin:/bin"]
        var out: URL { folder.appending(path: "out") }

        /// `run` is what happens for `swift test`: it has `$events`, `$files`, `$filter`, `$n` (which run it is), and `say <test> <kind> [more]`.
        init(_ run: String, build: String = "exit 0") throws {
            for d in ["UI", "bin/UI.xctest"] { try FileManager.default.createDirectory(at: folder.appending(path: d), withIntermediateDirectories: true) }
            try Data().write(to: folder.appending(path: "UI/Package.swift"))
            let script = #"""
            here=$(dirname "$0"); all="$*"
            case "$all" in
            *--show-bin-path*) echo "$here/bin"; exit 0;;
            "build --build-tests"*) \#(build);;
            "test list"*) echo "UI.S/a()"; echo "UI.S/b()"; echo "UI.Old/testOld"; exit 0;;
            esac
            filter=
            while [ $# -gt 0 ]; do case "$1" in --event-stream-output-path) events=$2;; --attachments-path) files=$2;; --filter) filter="$filter $2";; esac; shift; done
            echo "$VIY_TEST_IMAGE $all" >> "$here/calls"; n=$(grep -c "^$VIY_TEST_IMAGE " "$here/calls")
            say() { echo "{\"kind\":\"event\",\"payload\":{\"kind\":\"$2\",\"instant\":{\"since1970\":1},\"testID\":\"UI.S/$1()/A.swift:1:2\",\"messages\":[{\"symbol\":\"fail\",\"text\":\"it broke\"}]$3},\"version\":0}" >> "$events"; }
            test_() { echo "{\"kind\":\"test\",\"payload\":{\"kind\":\"function\",\"id\":\"UI.S/$1()/A.swift:1:2\",\"name\":\"$1()\",\"sourceLocation\":{\"_filePath\":\"$here/UI/Tests/A.swift\",\"line\":1}},\"version\":0}" >> "$events"; }
            end() { echo '{"kind":"event","payload":{"kind":"runEnded"},"version":0}' >> "$events"; }
            \#(run)
            """#
            let file = folder.appending(path: "swift")
            try Data(script.utf8).write(to: file)
            settings.images = ["one"]; settings.out = out.path
        }
        deinit { try? FileManager.default.removeItem(at: folder) }

        func run() throws -> TestReport {
            try TestRunner(package: folder.appending(path: "UI"), settings: settings, places: [TestMac(images: ["one", "two"].map { TestImage(name: $0, os: "15.6", accessibility: true) })], home: home.home, stop: stop,
                           swift: ["/bin/sh", folder.appending(path: "swift").path], environment: environment) { [news] n in news.with { $0.append(n) } }.run()
        }
        var calls: [String] { (try? String(contentsOf: folder.appending(path: "calls"), encoding: .utf8))?.split(separator: "\n").map(String.init) ?? [] }
    }
    private static let issue = #",\"issue\":{\"isKnown\":false,\"sourceLocation\":{\"_filePath\":\"$here/UI/Tests/A.swift\",\"line\":7}}"#

    @Test func aFailedTestRunsAgainAlone() throws {
        let s = try Setup("""
        case "$filter" in "") test_ a; test_ b; say b testStarted; say b testEnded;; *) test_ a;; esac
        say a testStarted
        if [ $n = 1 ]; then echo picture > "$files/a: 1.png"; say a valueAttached ",\\"attachment\\":{\\"path\\":\\"$files/a: 1.png\\",\\"_preferredName\\":\\"a: 1.png\\"}"; say a issueRecorded "\(Self.issue)"; fi
        say a testEnded; end; [ $n = 1 ] && exit 1; exit 0
        """)
        s.settings.images = ["one", "two"]; s.settings.retry = 2
        let r = try s.run()
        #expect(r.exitCode == 0 && r.systems.map(\.summary) == ["1 passed, 1 unstable", "1 passed, 1 unstable"], "\(r)")
        #expect(s.calls.count == 4 && s.calls[1].contains(#"--filter ^UI\.S/a\(\)/A\.swift:1:2$"#) && s.calls.allSatisfy { $0.contains("--skip-build") && $0.contains("--test-product UI") })
        #expect(r.notes.count == 1 && r.notes[0].contains("XCTest"))
        let a = try #require(r.systems[0].tests.first { $0.name == "a()" })
        #expect(a.attempts[0].issues == [TestIssue(text: "it broke", file: "Tests/A.swift", line: 7)] && a.attempts[0].files == [TestFile(name: "a: 1.png", path: "files/one/1/a- 1.png")])
        // It works as well at another place: nothing in it knows where it was made.
        let moved = s.folder.appending(path: "moved")
        try FileManager.default.moveItem(at: s.out, to: moved)
        for f in ["index.html", "report.json", "junit.xml", "summary.md"] { #expect(try !String(contentsOf: moved.appending(path: f), encoding: .utf8).contains(s.folder.path), "\(f)") }
        let links = try String(contentsOf: moved.appending(path: "index.html"), encoding: .utf8).matches(of: #/(?:href|src)="([^"#]+)"/#).map { String($0.1).removingPercentEncoding! }
        #expect(links.contains("files/one/1/a- 1.png") && links.allSatisfy { FileManager.default.fileExists(atPath: moved.appending(path: $0).path) }, "\(links)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: moved.appending(path: "files/one").path).sorted() == ["1", "log.txt"])
    }

    @Test func aCrashLeavesTheRestNotRun() throws {
        let s = try Setup("""
        test_ a; test_ b; say a testStarted; echo "A.swift:9: Fatal error: boom" >&2; exit 1
        """)
        let r = try s.run()
        #expect(r.exitCode == 1 && r.systems[0].summary == "1 failed, 1 not run" && r.systems[0].problem?.contains("Fatal error: boom") == true)
        #expect(s.news.with { $0.contains { if case .over(_, let t, _) = $0 { t.outcome == .failed } else { false } } })
    }

    @Test func whatNeverRanIsNoSuccess() throws {
        #expect(try Setup("echo 'error: something else' >&2; exit 1").run().exitCode == 2)
        let none = try Setup("end; exit 0").run()
        #expect(none.exitCode == 2 && none.systems[0].problem == "No test ran.")
        let broken = try Setup("exit 0", build: #"echo "$here/UI/Tests/A.swift:3:4: error: cannot find 'x' in scope"; exit 1"#), r = try broken.run()
        #expect(r.exitCode == 2 && r.problem == "The tests do not build:\nTests/A.swift:3:4: cannot find 'x' in scope" && broken.calls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: broken.out.appending(path: "junit.xml").path))
    }

    /// The process with the tests is a child of `swift test`, and has to go too.
    @Test func aStopLeavesNoProcess() throws {
        let s = try Setup(#"test_ a; say a testStarted; sleep 60 & echo $! > "$here/pid"; trap 'kill $!; exit 130' INT; echo "ViyTest: ready" >&2; wait"#)
        s.settings.images = ["one", "two"]
        let began = Date(), pid = s.folder.appending(path: "pid")
        Thread.detachNewThread { [stop = s.stop, news = s.news] in
            while !news.with({ $0.contains { if case .line = $0 { true } else { false } } }) { usleep(10_000) }
            stop.stop()
        }
        let r = try s.run()
        #expect(r.state == .stopped && r.exitCode == 2 && r.systems.map(\.summary) == ["1 not run", "no tests"] && s.calls.count == 1 && Date().timeIntervalSince(began) < 30)
        let child = try #require(Int32(String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(child, 0) != 0)
    }

    @Test func settingsReachTheTests() throws {
        let s = try Setup(#"echo "$A $B $VIY_TEST_IMAGE" > "$here/seen"; test_ a; say a testStarted; say a testEnded; end"#)
        s.settings.environment = ["A": "file", "B": "file"]; s.environment["B"] = "outside"; s.settings.filter = ["x|y"]; s.settings.options = ["-c", "release"]
        #expect(try s.run().exitCode == 0)
        #expect(try String(contentsOf: s.folder.appending(path: "seen"), encoding: .utf8) == "file outside one\n")
        #expect(s.calls[0].contains("--filter x|y") && s.calls[0].contains("-c release"))
    }

    @Test func theSummaryGoesBehindWhatIsThere() throws {
        let s = try Setup("test_ a; say a testStarted; say a testEnded; end"), file = s.folder.appending(path: "step.md")
        try Data("before\n".utf8).write(to: file)
        let r = try TestRunner(package: s.folder.appending(path: "UI"), settings: s.settings, places: [TestMac(images: [TestImage(name: "one", os: "15", accessibility: true)])], home: s.home.home, stop: s.stop, swift: ["/bin/sh", s.folder.appending(path: "swift").path], environment: s.environment) { _ in }
        _ = try r.run(); r.addSummary(to: file)
        #expect(try String(contentsOf: file, encoding: .utf8).hasPrefix("before\n## UI: passed"))
    }

    /// A test process that crashed can't delete its VM.
    @Test func vmsOfDeadTestsAreDeleted() throws {
        let h = TestHome()
        var dead = try h.add(.vms, "test-dead"), alive = try h.add(.vms, "test-alive"); try h.add(.vms, "test-of-a-person")
        var gone = ProcessMark.current; gone.started -= 1
        dead.meta.testOwner = gone; try dead.save(); alive.meta.testOwner = .current; try alive.save()
        var told: [String] = []
        h.home.sweepTestVMs { told.append($0) }
        #expect(h.home.names(.vms) == ["test-alive", "test-of-a-person"] && told.count == 1)
    }
}
