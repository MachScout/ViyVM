import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

private let ids = ["tests/test_editor.py::TestEditor::test_opens", "tests/test_editor.py::TestEditor::TestFind::test_opens", "tests/test_editor.py::test_language[uk]", "tests/test_editor.py::test_language[a/b [c]::d]",
                   "tests/test_editor.py::test_later", "tests/test_editor.py::test_known", "tests/test_editor.py::test_both", "tests/test_editor.py::test_raises"]

/// From pytest 8.4 and 9.2 with junit_family=xunit1, made shorter.
private let junit = #"""
<?xml version="1.0" encoding="utf-8"?><testsuites name="pytest tests"><testsuite name="pytest" errors="1" failures="3" skipped="2" tests="8" time="0.138"><testcase classname="tests.test_editor.TestEditor" name="test_opens" file="tests/test_editor.py" line="3" time="0.055" /><testcase classname="tests.test_editor.TestEditor.TestFind" name="test_opens" file="tests/test_editor.py" line="6" time="0.000" /><testcase classname="tests.test_editor" name="test_language[uk]" file="tests/test_editor.py" line="7" time="1.500"><properties><property name="attachment" value="test_language/screen.png" /><property name="attachment" value="../secret.txt" /><property name="attachment" value="/etc/hosts" /><property name="other" value="x" /></properties><failure message="AssertionError: the status&#10;assert 'en' != 'en'">language = 'uk'

&gt;   def test_language(language): assert language != "en"
E   AssertionError: the status

tests/test_editor.py:9: AssertionError</failure></testcase><testcase classname="tests.test_editor" name="test_language[a/b [c]::d]" file="tests/test_editor.py" line="7" time="0.000" /><testcase classname="tests.test_editor" name="test_later" file="tests/test_editor.py" line="9" time="0.000"><skipped type="pytest.skip" message="waits for &lt;a&gt; new image">/work/tests/test_editor.py:10: waits for &lt;a&gt; new image</skipped></testcase><testcase classname="tests.test_editor" name="test_known" file="tests/test_editor.py" line="13" time="0.000"><skipped type="pytest.xfail" message="issue 41" /></testcase><testcase classname="tests.test_editor" name="test_both" file="tests/test_editor.py" line="25" time="0.000"><properties><property name="attachment" value="test_both.txt" /></properties><failure message="assert 0">E   assert 0

tests/test_editor.py:26: AssertionError</failure></testcase><testcase classname="tests.test_editor" name="test_both" file="tests/test_editor.py" line="25" time="0.000"><properties><property name="attachment" value="test_both.txt" /></properties><error message="failed on teardown with &quot;RuntimeError: left open&quot;">E   RuntimeError: left open

tests/conftest.py:24: RuntimeError</error></testcase><testcase classname="tests.test_editor" name="test_raises" file="tests/test_editor.py" line="26" time="0.000"><failure message="ValueError: deep">tests/test_editor.py:28: 
_ _ _
/work/tests/helpers.py:29: in helper
../lib/python3.13/site-packages/viytest/_vm.py:80: ValueError</failure></testcase></testsuite></testsuites>
"""#

@Suite struct PytestRunTests {
    private let files = FileManager.default.temporaryDirectory.appending(path: "pytest-\(UUID().uuidString)")
    private func run() -> PytestRun { PytestRun(ids, package: URL(filePath: "/work"), files: files) }

    @Test func junitBecomesResults() throws {
        defer { try? FileManager.default.removeItem(at: files) }
        try FileManager.default.createDirectory(at: files.appending(path: "test_language"), withIntermediateDirectories: true)
        for f in ["test_language/screen.png", "test_both.txt"] { try Data("x".utf8).write(to: files.appending(path: f)) }
        let all = try #require(run().junit(Data(junit.utf8)))
        #expect(all.map(\.id) == ids)
        #expect(all.map(\.outcome) == [.passed, .passed, .failed, .passed, .skipped, .knownIssue, .failed, .failed])
        #expect(all[1].target == "tests.test_editor" && all[1].suites == ["TestEditor", "TestFind"] && all[1].name == "test_opens" && all[1].line == 7 && all[3].name == "test_language[a/b [c]::d]")
        #expect(all[4].reason == "waits for <a> new image" && all[4].seconds == nil && all[5].attempts[0].issues == [TestIssue(text: "issue 41", file: "tests/test_editor.py", line: 14, isKnown: true)])
        let language = all[2].attempts[0]
        #expect(language.seconds == 1.5 && language.issues[0].text == "AssertionError: the status\nassert 'en' != 'en'" && language.issues[0].line == 9 && language.issues[0].details[0].contains("language = 'uk'"))
        // Nothing from outside of the folder comes into a report that other people get.
        #expect(language.files.map(\.name) == ["screen.png"] && language.files[0].path.hasSuffix("test_language/screen.png"))
        let both = all[6].attempts[0]
        #expect(all[6].attempts.count == 1 && both.issues.map(\.place) == ["test_editor.py:26", "conftest.py:24"] && both.files.map(\.name) == ["test_both.txt"])
        // The line of the tests, not that of the library, and no folder of this Mac.
        #expect(all[7].attempts[0].issues[0].place == "helpers.py:29" && !all[7].attempts[0].issues[0].details[0].contains("/work"))
    }

    @Test func aBrokenFileIsNoFile() {
        #expect(run().junit(Data()) == nil && run().junit(Data(junit.utf8.prefix(900))) == nil)
        // One that was not told before is not lost.
        let r = PytestRun([], package: URL(filePath: "/work"), files: files).junit(Data(junit.utf8))
        #expect(r?.map(\.id) == ids)
    }

    @Test func theOutputTellsResultsAsTheyCome() {
        var r = run()
        let lines = ["collecting ... collected 8 items", "", "\(ids[0]) PASSED       [ 12%]", "\(ids[1]) hello", "PASSED", "\(ids[2]) FAILED [ 37%]", "\(ids[3]) PASSED [ 50%]", "\(ids[4]) SKIPPED (waits (long)) [ 62%]",
                     "\(ids[5]) XFAIL (issue 41) [ 75%]", "\(ids[6]) PASSED [ 87%]", "\(ids[6]) ERROR [ 87%]", "\(ids[6]) ERROR [ 87%]", "\(ids[7]) Fatal Python error: Segmentation fault", "FAILED \(ids[2]) - AssertionError"]
        let told = lines.compactMap { r.line($0) }
        #expect(told.map(\.id) == [ids[0], ids[1], ids[2], ids[3], ids[4], ids[5], ids[6], ids[6]] && told[4].reason == "waits (long)")
        #expect(PytestRun.label(told[1]) == "TestEditor › TestFind › test_opens")
        // After a crash there is no file.
        let all = r.results(nil, last: "Segmentation fault", stopped: false)
        #expect(all.map(\.outcome) == [.passed, .passed, .failed, .passed, .skipped, .knownIssue, .failed, .failed])
        #expect(all[7].attempts[0].issues[0].details == ["Segmentation fault"])
        #expect(r.results(nil, last: "", stopped: true)[7].outcome == .notRun)
        // What is in no file had no turn.
        #expect(r.results([], last: "", stopped: false).allSatisfy { $0.outcome == .notRun })
    }

    @Test func wordsOfPytest() {
        #expect(PytestRun.ids("a note\ntests/a.py::test_a\ntests/a.py::T::test_b[x y]\n\n2 tests collected in 0.01s\nb.py::no") == ["tests/a.py::test_a", "tests/a.py::T::test_b[x y]"])
        #expect(PytestRun.lastWords("x\ntests/a.py::t Fatal Python error: Aborted\nmore", 134) == "Fatal Python error: Aborted")
        #expect(PytestRun.lastWords("", 139).contains("signal 11") && PytestRun.lastWords("ERROR: not found: a.py", 4) == "not found: a.py" && PytestRun.lastWords("!!!!! _pytest.outcomes.Exit: no VM !!!!!", 2) == "_pytest.outcomes.Exit: no VM")
        #expect(PytestRun.errors("bad.py:1: in <module>\nE   ModuleNotFoundError: No module named 'x'\n=== short ===\nERROR bad.py\n", 2) == ["ModuleNotFoundError: No module named 'x'", "bad.py"])
        var s = TestSettings()
        #expect(PythonTests.expression(s) == nil)
        s.filter = ["login", "a and b"]; s.skip = ["slow"]
        #expect(PythonTests.expression(s) == "((login) or (a and b)) and not ((slow))")
    }
}

/// `viy test` as a whole, with a script in the place of `python3`.
@Suite struct PythonTestRunnerTests {
    private final class Setup {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pytest-\(UUID().uuidString)").resolvingSymlinksInPath(), home = TestHome(), stop = TestStop(), news = Locked([TestNews]())
        var settings = TestSettings(), marker = "conftest.py"

        /// `run` is what happens for a run: it has `$junit`, `$all` and `$n` (which run it is), and `case_ <name> [inside]`, `end`.
        init(_ run: String, collect: String = "echo t/test_a.py::test_a; echo t/test_a.py::test_b; echo; echo '2 tests collected'; exit 0", version: String = "echo pytest 9; exit 0") throws {
            try FileManager.default.createDirectory(at: folder.appending(path: "UI"), withIntermediateDirectories: true)
            let script = #"""
            here=$(dirname "$0"); all="$*"
            case "$all" in *--version*) \#(version);; *--collect-only*) \#(collect);; esac
            for w in "$@"; do case "$w" in --junitxml=*) junit=${w#--junitxml=};; esac; done
            echo "$VIY_TEST_IMAGE $PWD $all" >> "$here/calls"; n=$(grep -c "^$VIY_TEST_IMAGE " "$here/calls")
            case_() { cases="$cases<testcase classname=\"t.test_a\" name=\"$1\" file=\"t/test_a.py\" line=\"4\" time=\"1.5\">$2</testcase>"; }
            end() { echo "<testsuites><testsuite>$cases</testsuite></testsuites>" > "$junit"; }
            \#(run)
            """#
            try Data(script.utf8).write(to: folder.appending(path: "python"))
            settings.images = ["one"]; settings.out = folder.appending(path: "out").path
        }
        deinit { try? FileManager.default.removeItem(at: folder) }

        func run() throws -> TestReport {
            try Data().write(to: folder.appending(path: "UI/\(marker)"))
            return try TestRunner(package: folder.appending(path: "UI"), settings: settings, places: [TestMac(images: ["one", "two"].map { TestImage(name: $0, os: "15.6", accessibility: true) })], home: home.home, stop: stop,
                                  swift: ["/usr/bin/false"], python: ["/bin/sh", folder.appending(path: "python").path], environment: ["PATH": "/usr/bin:/bin"]) { [news] n in news.with { $0.append(n) } }.run()
        }
        var calls: [String] { (try? String(contentsOf: folder.appending(path: "calls"), encoding: .utf8))?.split(separator: "\n").map(String.init) ?? [] }
    }

    @Test(arguments: ["conftest.py", "pytest.ini", "pyproject.toml", "test_login.py", "login_test.py"]) func aFailedTestRunsAgainAlone(marker: String) throws {
        let s = try Setup("""
        if [ $n = 1 ]; then
            mkdir "$VIY_TEST_REPORT/a"; echo picture > "$VIY_TEST_REPORT/a/screen.png"
            echo "viytest: test-1 is ready"; echo "t/test_a.py::test_a FAILED [ 50%]"; echo "t/test_a.py::test_b PASSED [100%]"
            case_ test_a '<properties><property name="attachment" value="a/screen.png"/></properties><failure message="it broke">t/test_a.py:7: AssertionError</failure>'; case_ test_b; end; exit 1
        fi
        echo "t/test_a.py::test_a PASSED [100%]"; case_ test_a; end
        """)
        s.marker = marker; s.settings.images = ["one", "two"]; s.settings.retry = 1; s.settings.filter = ["a or b"]; s.settings.options = ["-p", "no:cacheprovider"]
        let r = try s.run()
        #expect(r.exitCode == 0 && r.problem == nil && r.systems.map(\.summary) == ["1 passed, 1 unstable", "1 passed, 1 unstable"], "\(r)")
        #expect(s.calls.count == 4 && s.calls[0].contains("\(s.folder.path)/UI ") && s.calls[0].hasSuffix("-k ((a or b))") && s.calls[1].hasSuffix(" t/test_a.py::test_a") && !s.calls[1].contains("-k ") && s.calls[1].contains("--rootdir=/private\(s.folder.path)/UI ") && s.calls[1].contains("-p no:cacheprovider"))
        let a = r.systems[0].tests[0].attempts[0]
        #expect(a.issues[0].text == "it broke" && a.issues[0].place == "test_a.py:7" && a.files == [TestFile(name: "screen.png", path: "files/one/1/screen.png")])
        #expect(FileManager.default.fileExists(atPath: s.folder.appending(path: "out/files/one/1/screen.png").path) && !FileManager.default.fileExists(atPath: s.folder.appending(path: "out/files/one/1-new").path))
        let lines = s.news.with { $0.compactMap { if case .line(_, let l) = $0 { l } else { nil } } }
        #expect(lines == ["test-1 is ready", "test-1 is ready"])
    }

    /// KILL and not SEGV: for a real crash macOS shows a window to whoever runs the tests.
    @Test func aCrashLeavesTheRestNotRun() throws {
        let r = try Setup(#"printf 't/test_a.py::test_a '; kill -KILL $$"#).run()
        #expect(r.exitCode == 1 && r.systems[0].summary == "1 failed, 1 not run" && r.systems[0].problem?.contains("signal 9") == true, "\(r)")
    }

    @Test func whatNeverRanIsNoSuccess() throws {
        let none = try Setup("exit 9", version: "echo '/usr/bin/python3: No module named pytest'; exit 1"), r = try none.run()
        #expect(r.exitCode == 2 && r.problem?.contains("has no pytest") == true && none.calls.isEmpty)
        let broken = try Setup("exit 9", collect: "echo 'E   ImportError: no x'; exit 2"), b = try broken.run()
        #expect(b.exitCode == 2 && b.systems[0].problem == "pytest can't read the tests:\nImportError: no x" && broken.calls.isEmpty)
        #expect(try Setup("exit 9", collect: "exit 5").run().systems[0].problem == "No test ran.")
        // Everything passed, and still pytest is not content: for example a plugin that wants more of the code covered.
        let cover = try Setup("case_ test_a; case_ test_b; end; echo 'ERROR: Coverage failure'; exit 1").run()
        #expect(cover.exitCode == 2 && cover.systems[0].problem == "No test failed, but Coverage failure")
        // It stopped before the last test.
        let early = try Setup("case_ test_a; end; exit 2").run()
        #expect(early.exitCode == 2 && early.systems[0].summary == "1 passed, 1 not run")
    }

    @Test(arguments: ["notes.txt", "testing.py", "test_login.txt"]) func aFolderWithoutTestsIsAnError(file: String) throws {
        let s = try Setup("")
        s.marker = file
        #expect { try s.run() } throws: { ($0 as? ViyError)?.message.contains("neither Package.swift nor files of pytest") == true }
    }

    /// The real Python of the Mac, without pytest: a shell in between starts it with SIGINT ignored, and its teardown needs that signal.
    @Test func aStopReachesPython() throws {
        let s = try Setup(#"""
        mkdir "$here/m"; printf 'import os, time\nprint("viytest: ready", flush=True)\ntry: time.sleep(60)\nexcept KeyboardInterrupt: open(os.environ["HERE"] + "/teardown", "w").close()\n' > "$here/m/pytest.py"
        HERE=$here PYTHONPATH=$here/m exec /usr/bin/python3 "$@"
        """#)
        Thread.detachNewThread { [stop = s.stop, news = s.news] in
            while !news.with({ $0.contains { if case .line = $0 { true } else { false } } }) { usleep(10_000) }
            stop.stop()
        }
        let r = try s.run()
        #expect(r.state == .stopped && r.systems[0].summary == "2 not run" && FileManager.default.fileExists(atPath: s.folder.appending(path: "teardown").path))
    }
}
