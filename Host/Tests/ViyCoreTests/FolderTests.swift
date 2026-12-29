import Foundation
import Synchronization
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct FolderTests {
    let t = TestHome()
    let other = FileManager.default.temporaryDirectory.appending(path: "viy-other-\(UUID().uuidString.prefix(8))")
    let home: Home
    private let clean: Cleaner
    final class Cleaner: Sendable { let url: URL; init(_ u: URL) { url = u }; deinit { try? FileManager.default.removeItem(at: url) } }

    init() throws {
        clean = Cleaner(other)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        home = Home(url: t.home.url, folders: [other])
    }

    @Test func aMachineIsFoundInAnyFolder() throws {
        try t.add(.images, "img"); try t.add(.vms, "a")
        try home.clone("img", to: "b", in: other)
        #expect(home.names(.vms) == ["a", "b"] && t.home.names(.vms) == ["a"])
        #expect(try home.open(.vms, "b").url.deletingLastPathComponent().path == other.path)
        #expect(home.list().map(\.name) == ["img", "a", "b"] && home.list().last?.folder == other.path)
        #expect(code { try home.clone("img", to: "b") } == .vmExists && code { try home.clone("img", to: "A", in: other) } == .vmExists, "one name in all folders")
        #expect(code { try home.clone("img", to: "c", in: URL(fileURLWithPath: "/tmp")) } == .badRequest)
        try home.deleteVM("b")
        #expect(home.names(.vms) == ["a"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.path).isEmpty)
    }

    @Test func movingKeepsEverything() throws {
        let b = try t.add(.vms, "a"); try Data("state".utf8).write(to: b.savedState)
        let held = try VMLock(b.url, .shared)
        #expect(code { try home.move("a", to: other) } == .vmInUse)
        held.release()
        try home.move("a", to: other)
        let there = try home.open(.vms, "a")
        #expect(there.url.path == other.appending(path: "a").path && there.config == b.config && there.savedAt != nil && !FileManager.default.fileExists(atPath: b.url.path))
        #expect(code { try home.move("a", to: other) } == .badRequest)
        // The main folder can be called by the path of the home too.
        try home.move("a", to: home.url)
        #expect(try home.open(.vms, "a").url.path == b.url.path)
        try FileManager.default.createDirectory(at: other.appending(path: "a"), withIntermediateDirectories: true)
        #expect(code { try home.move("a", to: other) } == .vmExists)
    }

    /// There the files are copied one by one, and what was kept about frozen pictures is a folder.
    @Test func aMoveToAnotherDiskKeepsEverythingToo() throws {
        let image = other.appending(path: "disk.dmg"), disk = other.appending(path: "disk")
        func hdiutil(_ arguments: String...) throws { _ = try MacReadings.output("/usr/bin/hdiutil", arguments, limit: 60) }
        try hdiutil("create", "-quiet", "-size", "20m", "-fs", "APFS", "-volname", "viy-other", image.path)
        try hdiutil("attach", "-quiet", "-nobrowse", "-noautoopen", "-mountpoint", disk.path, image.path)
        defer { try? hdiutil("detach", "-quiet", "-force", disk.path) }
        let home = Home(url: t.home.url, folders: [disk]), a = try t.add(.vms, "a")
        try #require(!Home.sameDisk(a.url, disk))
        try Data("1".utf8).write(to: FrozenPictures.folder(for: a, now: Date(timeIntervalSince1970: 0)).appending(path: "about.txt"))
        try home.move("a", to: disk)
        let there = try home.open(.vms, "a")
        #expect(there.url.path == disk.appending(path: "a").path && there.config == a.config && !FileManager.default.fileExists(atPath: a.url.path))
        #expect(try String(contentsOf: there.frozen.appending(path: "1970-01-01T000000Z/about.txt"), encoding: .utf8) == "1")
    }

    /// The VM on it would go on with files that are closed for good, and without its lock.
    @Test func aDiskThatGoesAwayIsNoticedAlsoWhenItIsBackAtOnce() async throws {
        let image = other.appending(path: "disk.dmg"), disk = other.appending(path: "disk"), vm = disk.appending(path: "a")
        func hdiutil(_ arguments: String...) throws { _ = try MacReadings.output("/usr/bin/hdiutil", arguments, limit: 60) }
        func connect() throws { try hdiutil("attach", "-quiet", "-nobrowse", "-noautoopen", "-mountpoint", disk.path, image.path) }
        try hdiutil("create", "-quiet", "-size", "20m", "-fs", "APFS", "-volname", "viy-gone", image.path)
        try connect()
        defer { try? hdiutil("detach", "-quiet", "-force", disk.path) }
        try FileManager.default.createDirectory(at: vm, withIntermediateDirectories: true)
        let lock = try VMLock(vm, .exclusive), folder = RunRecord.folder(vm), gone = Atomic(false)
        func isGone() -> Bool { gone.load(ordering: .relaxed) }
        let watch = try #require(DiskWatch(vm) { gone.store(true, ordering: .relaxed) })
        RunRecord(state: .running).write(vm)
        #expect(!isGone() && VMLock.isHeld(vm))

        try hdiutil("detach", "-quiet", "-force", disk.path)
        for _ in 0..<100 where !isGone() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(isGone())
        // Written as soon as the disk is there again.
        let failed = RunRecord(state: .failed, error: ViyError(.vmFailed, "gone"))
        async let written: Void = failed.write(vm, whenBack: folder)
        try connect(); await written
        #expect(RunRecord.read(vm) == failed && !VMLock.isHeld(vm))
        // Not over one that runs again, and not into another VM of that name.
        let again = try VMLock(vm, .exclusive); RunRecord(state: .running).write(vm)
        await failed.write(vm, whenBack: folder)
        #expect(RunRecord.read(vm)?.state == .running)
        again.release()
        await failed.write(vm, whenBack: folder.map { $0 + 1 })
        #expect(RunRecord.read(vm)?.state == .running)
        withExtendedLifetime((lock, watch)) {}
    }

    @Test func aTakenNameAndAMissingDiskAreShown() throws {
        try t.add(.vms, "a")
        let gone = other.appendingPathExtension("off")
        try FileManager.default.copyItem(at: t.home.folder(.vms).appending(path: "a"), to: other.appending(path: "a"))
        try FileManager.default.copyItem(at: t.home.folder(.vms).appending(path: "a"), to: other.appending(path: "far"))
        #expect(home.list().filter { $0.name == "a" }.map(\.state) == ["stopped", VMSummary.nameTaken])
        try FileManager.default.moveItem(at: other, to: gone); defer { try? FileManager.default.removeItem(at: gone) }
        #expect(home.list().filter { $0.state == VMSummary.away }.map(\.name) == ["a", "far"])
        #expect(home.names(.vms) == ["a"])
        #expect(throws: ViyError.self) { try home.open(.vms, "far") }
        #expect(code { try home.clone("a", to: "far") } == .vmExists, "its name is kept for it")
        // Such a path is written in two ways, depending on whether the folder is there.
        let odd = URL(fileURLWithPath: "/private/tmp/viy-odd-\(UUID().uuidString.prefix(8))"), h2 = { Home(url: t.home.url, folders: [odd]) }
        try FileManager.default.copyItem(at: gone, to: odd)
        #expect(h2().list().contains { $0.name == "far" && $0.state == "stopped" })
        try FileManager.default.removeItem(at: odd)
        #expect(h2().list().contains { $0.name == "far" && $0.state == VMSummary.away })
        #expect(code { try home.clone("a", to: "b", in: other) } == .badRequest && !FileManager.default.fileExists(atPath: other.path))
    }

    @Test func fullCopiesKeepHolesAndCanBeStopped() throws {
        let from = other.appending(path: "big"), to = other.appending(path: "copy")
        FileManager.default.createFile(atPath: from.path, contents: nil)
        let f = try FileHandle(forWritingTo: from)
        try f.truncate(atOffset: 1 << 30)
        for at in [0, 300 << 20, (1 << 30) - 5] as [UInt64] { try f.seek(toOffset: at); try f.write(contentsOf: Data((0..<5).map { UInt8($0 + 1) })) }
        try f.close()
        try CopyMeter([from], nil).copy(from, to: to)
        #expect(Home.room(to) < 1 << 26 && FileManager.default.contentsEqual(atPath: from.path, andPath: to.path))
        #expect(throws: CancellationError.self) { try CopyMeter([from], { _ in false }).copy(from, to: other.appending(path: "c2")) }

        let b = try t.add(.vms, "a")
        #expect(throws: CancellationError.self) { try home.clone("a", to: "b", fullCopy: true, progress: { _ in false }) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.url.deletingLastPathComponent().path) == ["a"])
    }

    @Test func whatACrashLeftIsRemoved() throws {
        let old = Date().addingTimeInterval(-100)
        func leave(_ name: String, _ date: Date) throws -> URL {
            let u = other.appending(path: name); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); try Data().write(to: u.appending(path: "disk.img"))
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: u.path); return u
        }
        let left = try leave(".partial-\(UUID().uuidString)", old), fresh = try leave(".partial-\(UUID().uuidString)", Date()), mine = try leave(".partial-notes", old)
        let working = try leave(".partial-\(UUID().uuidString)", old), lock = try VMLock(working, .shared)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: working.path)
        Home.sweep(other)
        let there = [left, fresh, mine, working].map { FileManager.default.fileExists(atPath: $0.path) }
        #expect(there == [false, true, true, true]); lock.release()
    }

    @Test func theListOfFolders() throws {
        let support = t.home.url.appending(path: "support"), none: [String: String] = [:]
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        func add(_ u: URL) -> ViyError.Code? { code { try Home.add(folder: u, support: support, environment: none) } }
        #expect(add(other) == nil)
        #expect(Home.current(environment: none, support: support).folders.map(\.path) == [other.path])
        #expect(add(other) == .badRequest && add(support) == .badRequest && add(t.home.url) == .badRequest && add(other.appending(path: "none")) == .badRequest)
        let vm = other.appending(path: "vm"); try FileManager.default.createDirectory(at: vm, withIntermediateDirectories: true)
        #expect(add(vm) == .badRequest)
        try Data("{}".utf8).write(to: vm.appending(path: "config.json"))
        let lock = try VMLock(vm, .exclusive)
        #expect(code { try Home.remove(folder: other, support: support, environment: none) } == .vmInUse); lock.release()
        #expect(code { try Home.add(folder: other, support: support, environment: ["VIY_HOME": "/tmp/y"]) } == .badRequest)
        try Home.remove(folder: other, support: support, environment: none)
        #expect(Preferences.read(support: support).folders == nil && FileManager.default.fileExists(atPath: vm.path))
        // With VIY_HOME the list of the person is not seen; a started program gets its own.
        #expect(Home.current(environment: ["VIY_HOME": "/tmp/y"], support: support).folders.isEmpty)
        #expect(Home.current(environment: home.environment, support: support) == home)
    }
}

/// A pipe that nobody writes into opens as little as a disk about which macOS asks.
final class Unanswered {
    let url = FileManager.default.temporaryDirectory.appending(path: "viy-question-\(UUID().uuidString.prefix(8))")
    init() { mkfifo(url.path, 0o600) }
    func answer() { close(open(url.path, O_WRONLY | O_NONBLOCK)) }
    deinit { answer(); try? FileManager.default.removeItem(at: url) }
}

@Suite struct FolderAccessTests {
    private let t = TestHome(), question = Unanswered()
    private var home: Home { Home(url: t.home.url, folders: [question.url]) }

    @Test func whatOpensIsFine() throws {
        try t.home.checkAccess { throw $0 }
        // That one is told by those who look for it.
        try Home(url: URL(filePath: "/Volumes/viy-none/VMs")).checkAccess { throw $0 }
    }

    @Test func aQuestionIsToldAndWaitedFor() throws {
        var told: [ViyError] = []
        try home.checkAccess(after: 0.2) { told.append($0); question.answer() }
        #expect(told.count == 1 && told[0].message.hasPrefix("\(question.url.path) does not open."), "\(told)")
        let began = Date()
        #expect(code { try home.checkAccess(after: 0.2) { throw $0 } } != nil && Date().timeIntervalSince(began) < 5)
    }

    @Test func whoNeedsThePermission() {
        func e(_ error: Int32?, _ environment: [String: String]) -> ViyError { Home.closed("/Volumes/D/VMs", error, environment) }
        #expect(e(EPERM, [:]).code == .folderClosed && e(EPERM, [:]).hint?.contains("Files & Folders") == true && e(nil, [:]).message.hasSuffix("asks at the screen whether this program may read it."))
        for far in [["VIY_FAR": "1"], ["SSH_CONNECTION": "a"]] { #expect(e(EPERM, far).code == .macUnavailable && e(EPERM, far).hint?.contains("full disk access for remote users") == true) }
        // The job in the session of the user knows that it was started from another Mac, but asks for itself.
        let session = ["VIY_FAR": "1", "VIY_SESSION": "here"]
        #expect(e(EPERM, session).hint?.hasSuffix("Files & Folders > ViyVM.") == true && e(nil, session).message.hasSuffix("the screen of the Mac with the VMs whether ViyVM may read it.") && e(nil, session).code == .macUnavailable)
        #expect(e(EACCES, [:]).hint == "See: ls -lde /Volumes/D/VMs")
    }

    @Test func aFolderOfSomebodyElse() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: t.home.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: t.home.url.path) }
        #expect { try t.home.checkAccess { throw $0 } } throws: { ($0 as? ViyError)?.message.contains("belongs to somebody else") == true }
    }
}
