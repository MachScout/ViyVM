import Foundation
import ViyCore
import ViyProtocol

/// `viy test` with real VMs: viy-e2e test-runs ventura-ax,macos-27-ax, from the folder of the repository, after Examples/build-probe.sh.
///
/// 1. The tests of Examples pass on every image; each has the VM and the time it told itself.
/// 2. A test that fails has its picture, one that fails once is unstable, one that crashes is named, and no VM stays.
/// 3. After Ctrl-C, and after `kill -9` of viy, no process with tests runs on, and the VM goes off.
func testRunChecks(_ home: Home, _ image: String) throws {
    let fm = FileManager.default, images = image.split(separator: ",").map(String.init), folder = fm.temporaryDirectory.appending(path: "viy-e2e-tests-\(UUID().uuidString.prefix(8))")
    let repository = URL(filePath: fm.currentDirectoryPath)
    guard fm.fileExists(atPath: repository.appending(path: "Examples/.build/Probe.app").path) else { throw Failure("run Examples/build-probe.sh first, and start this in the folder of the repository") }
    try fm.createDirectory(at: folder.appending(path: "UI/Tests/UI"), withIntermediateDirectories: true)
    let before = Set(home.names(.vms))
    // Only those of tests: somebody else may make VMs meanwhile.
    func left() -> [String] { home.names(.vms).filter { !before.contains($0) && (try? home.open(.vms, $0))?.meta.testOwner != nil } }

    func start(_ words: [String]) throws -> Process {
        let p = Process(); p.executableURL = Programs.viy; p.arguments = ["test"] + words
        try p.run()
        return p
    }
    func test(_ package: String, _ out: String, _ images: [String], _ more: [String] = []) throws -> (Int32, TestReport) {
        let to = folder.appending(path: out), p = try start(["--package-path", package, "--images", images.joined(separator: ","), "--out", to.path] + more)
        p.waitUntilExit()
        guard left().isEmpty else { throw Failure("VMs stayed: \(left())") }
        return (p.terminationStatus, try TestReport(contentsOf: to))
    }

    // VIY_FILTER=Probe takes only some of them, for a look at the rest.
    let some = ProcessInfo.processInfo.environment["VIY_FILTER"].map { ["--filter", $0] } ?? []
    let (code, all) = try test("Examples", "examples", images, some)
    guard code == 0, all.systems.map(\.image) == images, all.systems.allSatisfy(\.isWhole) else { throw Failure("Examples ended with \(code): \(all.verdict); see \(folder.path)/examples/index.html") }
    let ran = all.systems.flatMap(\.tests).filter { $0.outcome != .skipped }
    guard ran.allSatisfy({ $0.attempts.last?.machine?.hasPrefix("test-") == true && ($0.seconds ?? 0) > 0 }) else { throw Failure("a test did not tell its VM or its time") }
    for s in all.systems { print("\(s.name): \(s.summary) in \(spoken(s.seconds)), of that \(spoken(s.tests.compactMap(\.seconds).reduce(0, +))) in tests") }

    try Data("""
    // swift-tools-version:6.2
    import PackageDescription
    let package = Package(name: "UI", platforms: [.macOS("15.0")], dependencies: [.package(name: "ViyVM", path: "\(repository.path)")], targets: [.testTarget(name: "UI", dependencies: [.product(name: "ViyTest", package: "ViyVM")])])
    """.utf8).write(to: folder.appending(path: "UI/Package.swift"))
    try Data("""
    import Foundation
    import Testing
    import ViyTest
    let mark = "\(folder.path)/once"
    @Suite(.vm(.fromEnvironment(default: "none"), record: true), .serialized) struct UI {
        let vm = VM.current
        @Test func opens() async throws { _ = try await vm.launch("com.apple.TextEdit") }
        @Test func alwaysFails() async throws { try await vm.launch("com.apple.TextEdit").button("Not there").click(within: 1) }
        @Test func failsOnce() async throws {
            let first = !FileManager.default.fileExists(atPath: mark)
            try Data().write(to: URL(filePath: mark))
            #expect(!first)
        }
        // Not a real crash: for that macOS would show a window on this Mac. The signal may come only after the test is over, so it waits.
        @Test func crashes() async throws { if ProcessInfo.processInfo.environment["CRASH"] != nil { kill(getpid(), SIGKILL); try await Task.sleep(for: .seconds(60)) } }
        @Test func takesLong() async throws { if ProcessInfo.processInfo.environment["LONG"] != nil { try await Task.sleep(for: .seconds(300)) } }
    }
    """.utf8).write(to: folder.appending(path: "UI/Tests/UI/UI.swift"))
    let package = folder.appending(path: "UI").path, one = [images[0]]
    func named(_ r: TestReport, _ name: String) throws -> TestResult {
        guard let t = r.systems.first?.tests.first(where: { $0.name == name }) else { throw Failure("no result of \(name)") }
        return t
    }

    let (bad, failed) = try test(package, "failed", one, ["--retry", "1"])
    let always = try named(failed, "alwaysFails()"), files = always.attempts.flatMap(\.files)
    let once = try named(failed, "failsOnce()"), opens = try named(failed, "opens()")
    guard bad == 1, always.outcome == .failed, always.attempts.count == 2, once.outcome == .unstable, opens.outcome == .passed else { throw Failure("failing tests: \(bad), \(failed.systems[0].summary)") }
    for name in ["alwaysFails-screen.png", "alwaysFails-elements.txt", "alwaysFails-film.mp4"] {
        guard let f = files.first(where: { $0.name == name }), (try? fm.attributesOfItem(atPath: folder.appending(path: "failed/\(f.path)").path)[.size] as? Int).flatMap({ $0 }) ?? 0 > 0 else { throw Failure("no \(name) in the report") }
    }
    setenv("CRASH", "1", 1)
    let (crash, crashed) = try test(package, "crashed", one)
    unsetenv("CRASH")
    let culprit = try named(crashed, "crashes()")
    guard crash == 1, culprit.outcome == .failed, crashed.systems[0].problem?.hasPrefix("The test process ended before all tests were over") == true else { throw Failure("the crash: \(crash), \(crashed.systems[0])") }
    print("failed, unstable and crashed: ok")

    setenv("LONG", "1", 1); defer { unsetenv("LONG") }
    for signal in [SIGINT, SIGKILL] {
        let p = try start(["--package-path", package, "--images", one[0], "--filter", "takesLong", "--out", folder.appending(path: "stopped").path])
        func wait(_ what: String, _ seconds: Double, _ done: () -> Bool) throws {
            let end = Date().addingTimeInterval(seconds)
            while !done() { guard Date() < end else { p.terminate(); throw Failure("signal \(signal): \(what) not in \(Int(seconds)) s") }; usleep(200_000) }
        }
        try wait("a VM", 400) { left().contains { VMLock.isHeld(home.url.appending(path: "vms/\($0)")) && RunRecord.read(home.url.appending(path: "vms/\($0)"))?.state == .guestReady } }
        let owners = left().compactMap { try? home.open(.vms, $0).meta.testOwner }
        kill(p.processIdentifier, signal)
        try wait("the end of the tests", 30) { !p.isRunning && !owners.contains(where: \.isAlive) }
        try wait("the end of the VM", 60) { left().allSatisfy { !VMLock.isHeld(home.url.appending(path: "vms/\($0)")) } }
        if signal == SIGINT { guard p.terminationStatus == 130, left().isEmpty else { throw Failure("Ctrl-C ended with \(p.terminationStatus) and left \(left())") } }
        // Nobody was left to delete it; the next tests do that.
        home.sweepTestVMs { print($0) }
        guard left().isEmpty else { throw Failure("left after signal \(signal): \(left())") }
    }
    try? fm.removeItem(at: folder)
}
