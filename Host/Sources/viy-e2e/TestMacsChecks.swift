import Foundation
import ViyCore
import ViyProtocol

/// `viy test --macs` with real VMs: viy-e2e test-macs sequoia-ax,ventura-ax, from the folder of the repository. The other Mac needs the first image;
/// it is the one of VIY_MAC, or this one with a stand-in for `ssh`, as in `macs`. Both places for VMs on this Mac have to be free then.
///
/// 1. Two systems run at the same time, one here and one there, and each test ran in a VM of its Mac.
/// 2. After Ctrl-C and after `kill -9` of viy neither processes nor VMs stay, here and there.
func testMacsChecks(_ home: Home, _ image: String) throws {
    let fm = FileManager.default, images = image.split(separator: ",").map(String.init), repository = fm.currentDirectoryPath
    guard images.count == 2, fm.fileExists(atPath: repository + "/Host/Package.swift") else { throw Failure("give two images, and start this in the folder of the repository") }
    let far = try OtherMac(home, images[0]), folder = fm.temporaryDirectory.appending(path: "viy-e2e-pool-\(UUID().uuidString.prefix(8))")
    defer { far.remove([]) }
    let environment = far.environment.merging(["VIY_HOME": home.url.path]) { $1 }
    for (path, text) in [("UI/Package.swift", """
        // swift-tools-version:6.2
        import PackageDescription
        let package = Package(name: "UI", platforms: [.macOS("15.0")], dependencies: [.package(name: "ViyVM", path: "\(repository)")], targets: [.testTarget(name: "UI", dependencies: [.product(name: "ViyTest", package: "ViyVM")])])
        """), ("UI/Tests/UI/UI.swift", """
        import Foundation
        import Testing
        import ViyTest
        @Suite(.vm(.fromEnvironment(default: "none")), .serialized) struct UI {
            let vm = VM.current
            @Test func opens() async throws { _ = try await vm.launch("com.apple.TextEdit") }
            @Test func takesLong() async throws { if ProcessInfo.processInfo.environment["LONG"] != nil { try await Task.sleep(for: .seconds(300)) } }
        }
        """)] {
        let file = folder.appending(path: path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    let before = Set(home.names(.vms)), link = SSHLink(far.mac), old = Set(try link.list().filter { $0.kind == "vm" }.map(\.name))
    func here() -> [String] { home.names(.vms).filter { !before.contains($0) && (try? home.open(.vms, $0))?.meta.testOwner != nil } }
    func there() throws -> [VMSummary] { try link.list().filter { $0.kind == "vm" && !old.contains($0.name) } }
    func start(_ out: String, _ more: [String: String] = [:]) throws -> Process {
        let p = Process(); p.executableURL = LiveVM.viy; p.environment = environment.merging(more) { $1 }
        p.arguments = ["test", folder.appending(path: "UI").path, "--images", image, "--macs", "here,\(far.name)", "--out", folder.appending(path: out).path]
        try p.run()
        return p
    }

    let p = try start("both"); p.waitUntilExit()
    let r = try TestReport(contentsOf: folder.appending(path: "both"))
    guard p.terminationStatus == 0, r.systems.map(\.mac) == [far.name, "here"], r.systems.flatMap(\.tests).allSatisfy({ $0.attempts.last?.machine != nil }) else { throw Failure("ended with \(p.terminationStatus): \(r.verdict); see \(folder.path)/both/index.html") }
    let sum = r.systems.map(\.seconds).reduce(0, +)
    guard try here().isEmpty && there().isEmpty else { throw Failure("VMs stayed: \(here()), \(try there().map(\.name))") }
    // One after the other the run would take the sum of both.
    print("both Macs: \(spoken(r.seconds)) with the build, the runs \(spoken(sum)) together")

    for signal in [SIGINT, SIGKILL] {
        let p = try start("stopped", ["LONG": "1"])
        func wait(_ what: String, _ seconds: Double, _ done: () throws -> Bool) throws {
            let end = Date().addingTimeInterval(seconds)
            while try !done() { guard Date() < end else { p.terminate(); throw Failure("signal \(signal): \(what) not in \(Int(seconds)) s") }; usleep(500_000) }
        }
        try wait("a VM on both Macs", 400) { try here().contains { RunRecord.read(home.url.appending(path: "vms/\($0)"))?.state == .guestReady } && there().contains { $0.state == "guest_ready" } }
        kill(p.processIdentifier, signal)
        try wait("the end of viy", 90) { !p.isRunning }
        // After kill -9 nobody of viy is left; the shell around the tests cleans up.
        try wait("the end of the VMs", signal == SIGINT ? 5 : 90) { try here().isEmpty && there().isEmpty }
        print("signal \(signal): ok")
    }
    try? fm.removeItem(at: folder)
}
