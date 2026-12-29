import Foundation
import ViyProtocol

/// What `viy test` tells while it works.
public enum TestNews: Sendable {
    case building, built(Double)
    /// The VMs of the system are for the tests from now on; the number is known when they have been read.
    case system(SystemRun), tests(SystemRun, Int)
    case over(SystemRun, TestResult, label: String)
    /// A line of the test library: a VM is ready, or it waits for a place.
    case line(SystemRun, String)
    case again(SystemRun, Int, attempt: Int, of: Int)
    case systemOver(SystemRun)
    case note(String)
}

/// Gets a package of tests ready once, runs it on each system, and writes the report.
public final class TestRunner: Sendable {
    let package: URL, out: URL, settings: TestSettings, places: [TestMac], wishes: [TestWish], home: Home
    /// Those that could not be used at the beginning.
    private let gone: [TestMac]
    let environment: [String: String]
    private let tool: any TestTool
    private let stop: TestStop, tell: @Sendable (TestNews) -> Void
    private let report: Locked<TestReport>

    /// `swift` and `python` are the programs with their first words; tests put others there.
    public init(package: URL, settings: TestSettings, places: [TestMac], home: Home, stop: TestStop, swift: [String] = ["/usr/bin/env", "swift"], python: [String] = ["/usr/bin/env", "python3"], environment: [String: String] = ProcessInfo.processInfo.environment, tell: @escaping @Sendable (TestNews) -> Void) throws {
        let package = package.standardizedFileURL
        let names = (try? FileManager.default.contentsOfDirectory(atPath: package.path)) ?? []
        if names.contains("Package.swift") { tool = SwiftTests(swift: swift) } else if names.contains(where: PythonTests.isSign) { tool = PythonTests(python: python) } else {
            throw ViyError(.badRequest, "There are no tests in \(package.path): neither Package.swift nor files of pytest, such as test_login.py or conftest.py.", hint: "Say where they are: viy test UITests")
        }
        guard (0...9).contains(settings.retry ?? 0) else { throw ViyError(.badRequest, "Failed tests can run again up to 9 times.") }
        self.package = package; self.settings = settings; self.places = places.filter { $0.error == nil }; gone = places.filter { $0.error != nil }; self.home = home; self.stop = stop; self.tell = tell
        wishes = try TestWish.all(settings, on: places)
        out = URL(filePath: ((settings.out ?? "out") as NSString).expandingTildeInPath).standardizedFileURL
        // Those of the file are only for what nobody has set.
        var e = environment.merging(settings.environment ?? [:]) { a, _ in a }
        // The library and the program have to be of one version, so not whatever ViyVM.app macOS finds first.
        if (e["VIY_APP"] ?? "").isEmpty, let app = Programs.app { e["VIY_APP"] = app.path }
        // Each run gets its own.
        e["VIY_MAC"] = nil
        self.environment = e
        report = Locked(TestReport(package: package.lastPathComponent, viy: viyVersion, began: Date()))
    }

    public func run() throws -> TestReport {
        let began = Date()
        try ReportFolder.prepare(out)
        try save(began)
        do {
            for p in gone { lost(p, p.error!) }
            // Nothing is built for nobody.
            let some = wishes.contains { w in places.contains { w.image($0.images) != nil } }
            let parts = some ? try tool.prepare(task(out.appending(path: "files/build.txt"))) : []
            if !stop.isStopped { runAll(parts) }
        } catch let e as ViyError where !stop.isStopped { report.with { $0.problem = e.message } } catch where stop.isStopped {}
        report.with { $0.state = stop.isStopped ? .stopped : .done }
        try save(began)
        return report.with { $0 }
    }

    public var page: URL { out.appending(path: "index.html") }

    /// Puts `summary.md` at the end of a file: that of GITHUB_STEP_SUMMARY, where earlier steps may have written too.
    public func addSummary(to file: URL) {
        guard let text = try? Data(contentsOf: out.appending(path: "summary.md")) else { return }
        if !FileManager.default.fileExists(atPath: file.path) { try? Data().write(to: file) }
        guard let f = try? FileHandle(forWritingTo: file) else { return }
        _ = try? f.seekToEnd(); try? f.write(contentsOf: text + Data("\n".utf8))
    }

    private func save(_ began: Date) throws {
        let r = report.with { r in r.seconds = Date().timeIntervalSince(began); return r }
        try ReportFolder.write(r, to: out)
    }

    // MARK: Runs

    /// A Mac that can't be used is told in one sentence, and the others go on.
    private func lost(_ p: TestMac, _ e: ViyError) {
        // Ctrl-C in a terminal also ends ssh.
        if stop.isStopped { return }
        note("Without \(p.mac ?? TestMac.here): \(e.message)"); lostMacs.with { $0.append(p.mac ?? TestMac.here) }
    }
    private func note(_ text: String) { report.with { $0.notes.append(text) }; tell(.note(text)) }
    private let lostMacs = Locked([String]())

    private func runAll(_ parts: [String?]) {
        // Who takes which one is known when it begins.
        let systems = wishes.map { w -> SystemRun in
            guard places.count == 1, let i = w.image(places[0].images) else { return SystemRun(image: w.title) }
            return SystemRun(image: i.name, os: i.os, mac: places[0].mac)
        }
        report.with { $0.systems = systems }
        let began = report.with { $0.began }
        let left = TestMac.handOut(wishes, to: places, while: { [stop] in !stop.isStopped }, check: { [self] p in
            guard let mac = p.link else { return true }
            do { try TestMac.check(mac); return true } catch { lost(p, error as? ViyError ?? ViyError(.macUnavailable, "\(error)")); return false }
        }) { [self] at, place, image in
            let start = Date()
            var s = SystemRun(image: image.name, os: image.os, mac: place.mac)
            let first = s
            report.with { $0.systems[at] = first }
            tell(.system(s))
            do { try run(&s, place, parts) } catch { s.problem = (error as? ViyError)?.message ?? "\(error)" }
            // A test process that crashed or was stopped can't delete its VM any more.
            let now = s
            TestMac.sweep(place.link, home, afterAnEnd: s.problem != nil) { tell(.line(now, $0)) }
            s.seconds = Date().timeIntervalSince(start)
            let whole = s
            report.with { $0.systems[at] = whole }
            tell(.systemOver(s))
            // Whatever happens later, for example to this Mac: what is known is on the disk.
            try? save(began)
        }
        if !stop.isStopped {
            for i in left {
                let names = lostMacs.with { $0.joined(separator: ", ") }
                report.with { $0.systems[i].problem = "It could not run: \(names) can't be used now, and no other Mac has an \(wishes[i])." }
                tell(.systemOver(report.with { $0.systems[i] }))
            }
        }
        // Those that had no turn before the stop.
        if stop.isStopped { report.with { r in for i in r.systems.indices where r.systems[i].log == nil { r.systems[i].problem = "The run was stopped before this system had its turn." } } }
    }

    private func run(_ s: inout SystemRun, _ place: TestMac, _ parts: [String?]) throws {
        var folder = "files/\(s.key)", n = 1
        // Two wishes can mean one image on this Mac and different ones on another.
        while FileManager.default.fileExists(atPath: out.appending(path: folder).path) { n += 1; folder = "files/\(s.key)-\(n)" }
        try FileManager.default.createDirectory(at: out.appending(path: folder), withIntermediateDirectories: true)
        s.log = "\(folder)/log.txt"
        var number = 0
        for part in parts where !stop.isStopped {
            number += 1
            try once(&s, place, part, "\(folder)/\(number)")
        }
        let times = settings.retry ?? 0
        for n in 0..<times where !stop.isStopped {
            let bad = s.tests.filter { $0.outcome == .failed || $0.outcome == .notRun }
            if bad.isEmpty { break }
            tell(.again(s, bad.count, attempt: n + 1, of: times))
            // What went wrong with the whole run may be over now, and is told again if not.
            s.problem = nil
            for part in parts where !stop.isStopped {
                let mine = bad.filter { part == nil || $0.target == part }
                if mine.isEmpty { continue }
                number += 1
                try once(&s, place, part, "\(folder)/\(number)", again: mine)
            }
        }
        if stop.isStopped { s.problem = "The run was stopped." }
        else if s.tests.isEmpty, s.problem == nil { s.problem = settings.filter == nil && settings.skip == nil ? "No test ran." : "No test fits --filter and --skip." }
    }

    /// One process with tests; its VMs are its own. `folder` gets what they attach.
    private func once(_ s: inout SystemRun, _ place: TestMac, _ part: String?, _ folder: String, again: [TestResult]? = nil) throws {
        // The tests write their files here; under their last names they come into `folder`.
        let files = out.appending(path: "\(folder)-new"), log = out.appending(path: s.log!)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: files) }
        if !FileManager.default.fileExists(atPath: log.path) { try Data().write(to: log) }
        var t = task(log)
        t.environment["VIY_TEST_IMAGE"] = s.image
        if let mac = place.link { t.environment["VIY_MAC"] = mac.name }
        var o = try tool.run(t, on: s, part, again: again, files: files)
        try Attachments.move(&o.results, to: out, folder)
        s.add(o.results)
        for n in o.notes where !s.notes.contains(n) { s.notes.append(n) }
        if let p = o.problem { s.problem = p }
    }

    private func task(_ log: URL) -> TestTask {
        TestTask(package: package, settings: settings, environment: environment, stop: stop, log: log, isAlone: places.count == 1, tell: tell) { [self] in note($0) }
    }
}

extension Programs {
    /// `ViyVM.app` that this program is in, or that lies next to it.
    public static var app: URL? {
        if let c = contents(here) { return c.deletingLastPathComponent() }
        let beside = here.appending(path: "ViyVM.app")
        return FileManager.default.fileExists(atPath: beside.path) ? beside : nil
    }
}
