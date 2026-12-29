import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

struct TestCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "test", abstract: "Run UI tests on several versions of macOS, with one report.",
        discussion: """
        Runs the tests of a folder on one image after another. With Package.swift they are tests of Swift Testing; with \
        test_….py, conftest.py, pytest.ini or pyproject.toml they are tests of pytest, run by the python3 of PATH:

          viy test UITests --macos 13,15,27 --out out
          viy test UITests --images ventura-ax,sequoia-ax --retry 1

        --macos takes the newest image with Accessibility of each version. The tests have to use the image of \
        VIY_TEST_IMAGE, in Swift with .vm(.fromEnvironment(default: "sequoia")).

        With other Macs of yours, see viy macs, each takes a system as soon as it is free; the package is built once, here:

          viy test UITests --macos 13,15,27 --macs here,studio

        What is always the same can stay in \(TestSettings.fileName) in that folder; options count more:

          {"macos": ["13", "15", "27"], "retry": 1, "out": "../out"}

        The report is out/index.html, with junit.xml, report.json and summary.md for programs. The folder can be moved. \
        On GitHub Actions the summary is also shown on the page of the job.

        Ends with 0 when all tests passed, 1 when tests failed, 2 when not everything could run. Ctrl-C ends the tests, deletes \
        their VM, and writes the report of what is known.
        """)
    @Argument(help: "Folder with the tests; without it the current one.") var folder: String?
    @Option(help: "The same folder, as swift test calls it.") var packagePath: String?
    @Option(help: "Images, divided by commas.") var images: String?
    @Option(help: "Versions of macOS, divided by commas, such as 13,15.6.") var macos: String?
    @Option(help: "Macs that run the VMs, divided by commas: names of viy macs, and here for this one. Without it only this Mac.") var macs: String?
    @Option(help: "Folder for the report; out without it. The last report in it is replaced.") var out: String?
    @Option(help: "Run failed tests again up to this many times, on a new VM. One that passes then is shown as unstable.") var retry: Int?
    @Option(help: "Only tests that fit: a regular expression as for swift test, or an expression as for pytest -k; may be repeated.") var filter: [String] = []
    @Option(help: "Without tests that fit; may be repeated.") var skip: [String] = []
    @Argument(parsing: .postTerminator, help: "After --: more options for swift build and swift test, such as -c release, or for pytest.") var options: [String] = []
    @OptionGroup var common: Common

    func validate() throws {
        if images != nil, macos != nil { throw ValidationError("Use either --images or --macos.") }
        if macs != nil, common.mac != nil { throw ValidationError("Name the Macs in --macs.") }
        if folder != nil, packagePath != nil { throw ValidationError("Name the folder with the tests once.") }
    }

    func settings(_ package: URL, _ environment: [String: String] = ProcessInfo.processInfo.environment) throws -> TestSettings {
        func list(_ s: String?) -> [String]? { s?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        var s = TestSettings()
        s.images = list(images); s.macos = list(macos); s.macs = list(macs) ?? common.mac.map { [$0] }; s.retry = retry; s.out = out
        s.filter = filter.isEmpty ? nil : filter; s.skip = skip.isEmpty ? nil : skip; s.options = options.isEmpty ? nil : options
        // As for all commands about VMs. The file is for everybody, the environment of this person counts more.
        if s.macs == nil, let one = environment["VIY_MAC"], !one.isEmpty { s.macs = [one] }
        return try TestSettings.read(package).with(s)
    }

    func run() throws {
        let package = URL(filePath: ((folder ?? packagePath ?? ".") as NSString).expandingTildeInPath), stop = TestStop()
        // With --json the answer is the report, and what happens meanwhile goes beside it.
        let lines = TestLines(to: common.json ? .standardError : .standardOutput)
        let runner: TestRunner
        do {
            let home = common.home, settings = try settings(package)
            runner = try TestRunner(package: package, settings: settings, places: TestMac.find(settings.macs, home), home: home, stop: stop) { lines.tell($0) }
        } catch let e as ViyError { throw Self.couldNotRun(e, common.json) }
        let signals = Signals {
            lines.write("Stopping the tests and deleting their VM. Once more to leave at once.")
            stop.stop()
        }
        let report: TestReport
        do { report = try runner.run() } catch let e as ViyError { throw Self.couldNotRun(e, common.json) }
        if let file = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"], !file.isEmpty { runner.addSummary(to: URL(filePath: file)) }
        if common.json { FileHandle.standardOutput.write(try report.json + Data("\n".utf8)) }
        lines.end(report, runner.page)
        if let s = signals.first { throw ExitCode(128 + s) }
        if report.exitCode != 0 { throw ExitCode(report.exitCode) }
    }

    /// An error here is 2: 1 means that tests failed.
    private static func couldNotRun(_ e: ViyError, _ json: Bool) -> ExitCode {
        if json { Output.json(["error": e], to: .standardError) } else { FileHandle.standardError.write(Data(Failure.text(e).utf8)) }
        return ExitCode(2)
    }
}

/// Calls back at the first SIGINT, SIGTERM or SIGHUP, and leaves at the second.
final class Signals: @unchecked Sendable {
    private var sources: [any DispatchSourceSignal] = []
    private let lock = NSLock()
    private var got: Int32?
    var first: Int32? { lock.withLock { got } }

    init(_ then: @escaping @Sendable () -> Void) {
        for s in [SIGINT, SIGTERM, SIGHUP] {
            signal(s, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: s, queue: .global())
            source.setEventHandler { [unowned self] in
                // Closing its pipe is enough for the tests: a shell ends them, see TestProcess.
                if lock.withLock({ if got != nil { return true }; got = s; return false }) { _exit(128 + s) }
                then()
            }
            source.activate()
            sources.append(source)
        }
    }
}

/// What a person sees while the tests run: a line for each test, the same in a terminal and in the log of a CI job.
final class TestLines: @unchecked Sendable {
    private let file: FileHandle, lock = NSLock()
    init(to file: FileHandle) { self.file = file }
    func write(_ s: String) { lock.withLock { file.write(Data((s + "\n").utf8)) } }

    func tell(_ n: TestNews) { if let t = Self.text(n) { write(t) } }

    static func text(_ n: TestNews) -> String? {
        switch n {
        case .building: "Building the tests"
        case .built(let s): "Built in \(spoken(s))"
        case .system(let s): "\n\(s.name)"
        case .tests(_, let n): "  \(n) \(n == 1 ? "test" : "tests")"
        case .line(let s, let text): "  \(from(s))\(text)"
        case .note(let text): "Note: \(text)"
        case .again(let s, let n, let attempt, let of): "  \(from(s))once more, \(n) \(n == 1 ? "test" : "tests")\(of > 1 ? " (\(attempt) of \(of))" : "")"
        case .systemOver(let s): "  \(from(s))\(s.summary) in \(spoken(s.seconds))" + (s.problem.map { "\n  \(from(s))\($0)" } ?? "")
        case .over(let s, let t, let label): over(s, t, label)
        }
    }

    /// Of which Mac, when there may be several: they run at the same time.
    private static func from(_ s: SystemRun) -> String { s.mac == nil ? "" : "[\(s.name)] " }

    private static func over(_ s: SystemRun, _ t: TestResult, _ label: String) -> String {
        let mark = switch t.outcome { case .passed, .knownIssue: "✓"; case .skipped: "–"; default: "✗" }
        var out = "  \(from(s))\(mark) \(label)" + (t.seconds.map { "  \(spoken($0))" } ?? "")
        if t.outcome == .skipped { out += "  skipped" + (t.reason.map { ": \($0)" } ?? "") }
        if t.outcome == .knownIssue { out += "  known issue" }
        guard t.outcome == .failed else { return out }
        for i in t.attempts.flatMap(\.issues) where !i.isKnown {
            out += "\n      \(i.text.replacingOccurrences(of: "\n", with: "\n      "))\(i.arguments.map { " (with \($0))" } ?? "")\(i.file.map { "\n      \($0)\(i.line.map { ":\($0)" } ?? "")" } ?? "")"
        }
        return out
    }

    func end(_ r: TestReport, _ page: URL) {
        var out = "\n"
        if let p = r.problem { out += p + "\n" }
        if r.systems.count > 1 { out += r.systems.map { "\($0.name): \($0.summary)\n" }.joined() }
        out += "\(r.package): \(r.verdict), \(spoken(r.seconds))\nReport: \(page.path)"
        write(out)
    }
}
