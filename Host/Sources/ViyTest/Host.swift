import AppKit
import Foundation
import Synchronization
import ViyCore
import ViyProtocol

/// What this Mac has for the tests: ViyVM.app, the folder with the images, and the places for VMs.
struct Host: Sendable {
    let home: Home
    /// The `viy` that runs machines.
    let viy: URL
    /// Of `viy`.
    let version: String
    /// Seconds to wait for a free place.
    let patience: Double
    /// Set when VIY_MAC names another Mac: the machines run there, and `home` is only for what stays here.
    var desk: FarDesk? = nil

    static func find(_ environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Host {
        let patience = environment["VIY_TEST_WAIT"].flatMap(Double.init) ?? 300
        // ssh starts the viy over there, and says so when it has another version. Here none is needed.
        if let desk = try desk(environment) { return Host(home: .current(environment: environment), viy: URL(filePath: "/usr/bin/false"), version: viyVersion, patience: patience, desk: desk) }
        let app: URL
        if let path = environment["VIY_APP"], !path.isEmpty { app = URL(filePath: path) } else {
            guard let found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.machscout.viyvm") else {
                throw VMTestError(message: "ViyVM.app was not found. Open it once on this Mac, or say in VIY_APP where it is.")
            }
            app = found
        }
        let viy = app.appending(path: "Contents/Helpers/ViyVM Runner.app/Contents/MacOS/viy")
        guard FileManager.default.isExecutableFile(atPath: viy.path) else { throw VMTestError(message: "\(app.path) is not ViyVM.app: there is no viy in it.") }
        return Host(home: .current(environment: environment), viy: viy, version: try checkVersion(viy, app), patience: patience)
    }

    private static let desks = Mutex<FarDesk?>(nil)
    /// One for the whole process: it holds the lock over there and owns the machines.
    static func desk(_ environment: [String: String] = ProcessInfo.processInfo.environment) throws -> FarDesk? {
        guard let mac = try Mac.fromEnvironment(environment) else { return nil }
        return try desks.withLock { old in
            if let old, old.mac == mac, old.isOpen { return old }
            let new = try FarDesk(mac)
            old = new
            return new
        }
    }

    /// What a person adds to a command about a machine of these tests.
    static var there: String { ProcessInfo.processInfo.environment["VIY_MAC"].flatMap { $0.isEmpty ? nil : " --mac \($0)" } ?? "" }

    private static func checkVersion(_ viy: URL, _ app: URL) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = viy; p.arguments = ["--version"]; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        p.waitUntilExit()
        guard sameVersion(text, viyVersion) else {
            throw VMTestError(message: "ViyTest \(viyVersion) and \(app.path) (\(text.isEmpty ? "unknown version" : text)) are of different versions. Use the same version of both.")
        }
        return text
    }
    /// Only the last number may differ.
    static func sameVersion(_ a: String, _ b: String) -> Bool {
        guard let a = OSVersion(a), let b = OSVersion(b) else { return false }
        return (a.major, a.minor) == (b.major, b.minor)
    }

    /// Done here, or on the Mac of VIY_MAC.
    @discardableResult
    func ask(_ job: DeskJob) throws -> JSONValue {
        if let desk { return try desk.ask(job) }
        return try TestDesk(home) { try home.start($0, executable: viy, network: $1, waitForGuest: true) }.perform(job)
    }

    /// Deletes machines whose tests are gone, for example killed. Only those with the mark; the name says nothing.
    func sweep() { do { try (ask(.sweep).decode() as [String]).forEach(say) } catch { say("could not look for machines of earlier runs: \(error)") } }
    func remove(_ name: String) throws { try ask(.remove(name: name)) }
    /// Other machines that run now.
    func running() -> [String] { (try? ask(.running).decode()) ?? [] }
    func images() throws -> [TestImage] { try ask(.images).decode() }
    func connection(_ vm: String, purpose: String) -> Connection { Connection(home: home, mac: desk?.mac, vm: vm, purpose: purpose) }
}

/// Lets one process at a time have a test machine: two of them slow each other down until times run out.
final class TestLock: Sendable {
    private let fd: Int32, desk: FarDesk?, taken = Mutex(false)
    private init(_ fd: Int32, _ desk: FarDesk?) { self.fd = fd; self.desk = desk }
    /// Who waited in vain must not give away what another one has.
    deinit { if let desk, taken.withLock({ $0 }) { _ = try? desk.ask(.unlock) }; close(fd) }

    /// With `desk` also the lock of the Mac over there. That one is of the whole process, so suites of one process need the one here too.
    static func take(_ home: Home, patience: Double, desk: FarDesk? = nil) async throws -> TestLock {
        // In a CI agent nobody sees the question of macOS.
        try await blocking { try home.checkAccess { say("\($0.message) \($0.hint ?? "")") } }
        let folder = home.url.appending(path: "run")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appending(path: desk.map { "tests-\($0.mac.name).lock" } ?? "tests.lock")
        let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw VMTestError(message: "Can't open \(file.path): \(String(cString: strerror(errno))).") }
        let lock = TestLock(fd, desk), end = Date().addingTimeInterval(patience)
        var told = false
        while !(try await blocking { try lock.attempt() }) {
            guard Date() < end else { throw VMTestError(message: "Other tests did not free the test VM in \(seconds(patience)). VIY_TEST_WAIT sets how long to wait.") }
            if !told { told = true; say("waiting: other tests on \(desk?.mac.name ?? "this Mac") use the test VM") }
            try await Task.sleep(for: .milliseconds(500))
        }
        return lock
    }
    private func attempt() throws -> Bool {
        guard try flock(fd, LOCK_EX | LOCK_NB) == 0 && desk?.ask(.lock).bool != false else { return false }
        taken.withLock { $0 = true }
        return true
    }
}
