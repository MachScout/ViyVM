import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct IdentityTests {
    // Taken from a VM that was installed and booted; only the number in the identifier is another one.
    let knownModel = "YnBsaXN0MDDTAQIDBAUGXxAZRGF0YVJlcHJlc2VudGF0aW9uVmVyc2lvbl8QD1BsYXRmb3JtVmVyc2lvbl8QEk1pbmltdW1TdXBwb3J0ZWRPUxABEAKjBwgIEA0QAAgPKz1SVFZaXAAAAAAAAAEBAAAAAAAAAAkAAAAAAAAAAAAAAAAAAABe"
    let knownIdentifier = "YnBsaXN0MDDRAQJURUNJRBMBI0VniavN7wgLEAAAAAAAAAEBAAAAAAAAAAMAAAAAAAAAAAAAAAAAAAAZ"

    @Test func v1ModelMeansTheSameAsAKnownOne() throws {
        let a = try PropertyListSerialization.propertyList(from: MachineIdentity.v1Model(), format: nil) as? NSDictionary
        let b = try PropertyListSerialization.propertyList(from: Data(base64Encoded: knownModel)!, format: nil) as? NSDictionary
        #expect(a != nil && a == b)
        #expect(MachineIdentity.modelVersion(MachineIdentity.v1Model()) == 1)
    }

    @Test func identifierMatchesAKnownOne() {
        let known = Data(base64Encoded: knownIdentifier)!
        #expect(MachineIdentity.ecid(known) == 0x0123456789ABCDEF)
        #expect(MachineIdentity.identifier(ecid: 0x0123456789ABCDEF) == known)
        #expect(MachineIdentity.udid(model: MachineIdentity.v1Model(), identifier: known) == "0000FE00-0123456789ABCDEF")
    }

    @Test(arguments: [1, 0x1122334455667788, UInt64(Int64.max), 1 << 63, .max]) func ecidRoundTrips(ecid: UInt64) {
        #expect(MachineIdentity.ecid(MachineIdentity.identifier(ecid: ecid)) == ecid)
    }

    @Test func newModelHasNoPredictedUDID() {
        #expect(MachineIdentity.udid(model: v2Model, identifier: MachineIdentity.identifier(ecid: 1)) == nil)
        #expect(MachineIdentity.udid(model: Data([1, 2]), identifier: Data()) == nil)
    }

    @Test func parsesECID() throws {
        #expect(try MachineIdentity.parseECID("0x1122334455667788") == 0x1122334455667788)
        #expect(try MachineIdentity.parseECID("42") == 42)
        for bad in ["", "0x", "0", "zz", "-1", "0x11223344556677889"] { #expect(code { _ = try MachineIdentity.parseECID(bad) } == .badRequest) }
    }

    @Test func randomMACIsLocalUnicast() {
        for _ in 0..<100 { let first = UInt8(MachineIdentity.randomMAC().prefix(2), radix: 16)!; #expect(first & 3 == 2) }
    }
}

@Suite struct BundleTests {
    let t = TestHome()

    @Test func unknownKeysAndBigNumbersSurvive() throws {
        var b = try t.add(.vms, "a")
        var raw = b.config.raw; raw["future"] = .object(["x": .array([.int(1), .null])]); raw["display"] = .object(["width": .int(1024), "height": .int(768), "unit": .string("px")])
        b = VMBundle(url: b.url, config: VMConfig(raw: raw), meta: b.meta); b.config.display = (1280, 800); try b.save()
        let back = try t.home.open(.vms, "a")
        #expect(back.config.raw["future"] == .object(["x": .array([.int(1), .null])]))
        #expect(back.config.raw["display"]?["unit"] == .string("px"))
        #expect(back.config.display == (1280, 800) && back.config.memorySize == 8 << 30)
    }

    @Test(arguments: ["{", "[]", "{}", #"{"os":"linux"}"#]) func brokenConfigIsExplained(text: String) throws {
        let b = try t.add(.vms, "a"); try Data(text.utf8).write(to: b.configURL)
        #expect(code { _ = try t.home.open(.vms, "a") } == .badVM)
    }

    @Test func missingAndBadNames() {
        #expect(code { _ = try t.home.open(.vms, "none") } == .vmNotFound)
        for bad in ["", "..", "a/b", ".x", "-x", "a b", String(repeating: "a", count: 65)] { #expect(code { _ = try t.home.open(.vms, bad) } == .badRequest) }
    }

    @Test func onlyOneRunner() throws {
        let b = try t.add(.vms, "a")
        #expect(!VMLock.isHeld(b.url))
        let lock = try VMLock(b.url, .exclusive)
        // Reading and closing other files of the VM must not drop the lock.
        _ = try t.home.open(.vms, "a"); close(open(b.url.appending(path: "lock").path, O_RDONLY))
        #expect(VMLock.isHeld(b.url))
        #expect(code { _ = try VMLock(b.url, .exclusive) } == .vmInUse)
        lock.release()
        // Another test may start a program right now, which has the descriptor until its exec.
        for _ in 0..<50 where VMLock.isHeld(b.url) { usleep(10_000) }
        #expect(!VMLock.isHeld(b.url))
    }

    @Test func aGlanceAtTheLockIsNoOwner() throws {
        let b = try t.add(.vms, "a"), glance = open(b.url.appending(path: "lock").path, O_RDWR | O_CREAT, 0o600)
        #expect(flock(glance, LOCK_EX | LOCK_NB) == 0)
        Thread.detachNewThread { usleep(50_000); close(glance) }
        try VMLock(b.url, .exclusive).release()
    }

    @Test func homeComesFromEnvironmentThenSettings() throws {
        let support = t.home.url.appending(path: "support")
        #expect(Home.current(environment: [:], support: support).url.path == support.path)
        try Home.save(URL(fileURLWithPath: "/tmp/x"), support: support)
        #expect(Home.current(environment: [:], support: support).url.path == "/tmp/x")
        #expect(Home.current(environment: ["VIY_HOME": "/tmp/y"], support: support).url.path == "/tmp/y")
    }

    @Test func socketPathsFit() throws {
        let tmp = URL(fileURLWithPath: "/var/folders/ab/cdefghijklmnopqrstuvwxyz012345/T")
        #expect(try Home(url: URL(fileURLWithPath: "/Volumes/External/ViyVM")).socketURL("vm", temporary: tmp).path == "/Volumes/External/ViyVM/run/vm.sock")
        let long = Home(url: URL(fileURLWithPath: "/" + String(repeating: "x", count: 120))), other = Home(url: URL(fileURLWithPath: "/" + String(repeating: "y", count: 120)))
        for name in ["vm", String(repeating: "n", count: 64)] {
            let path = try long.socketURL(name, temporary: tmp).path
            #expect(path.utf8.count <= Home.maxSocketPath)
            #expect(try other.socketURL(name, temporary: tmp).path != path)
        }
    }
}

@Suite struct CloneTests {
    let t = TestHome()

    @Test func aProcessIsKnownByItsStart() throws {
        let me = ProcessMark.current
        #expect(me.isAlive && me.pid == getpid())
        var other = me; other.started -= 1
        #expect(!other.isAlive)
        let p = Process(); p.executableURL = URL(filePath: "/bin/sleep"); p.arguments = ["30"]
        try p.run()
        let mark = try #require(ProcessMark(pid: p.processIdentifier))
        #expect(mark.isAlive)
        p.terminate(); p.waitUntilExit()
        #expect(!mark.isAlive && ProcessMark(pid: p.processIdentifier) == nil)
    }

    @Test func onlyTheCopyOfTestsIsMarked() throws {
        let t = try TestHome()
        _ = try t.add(.images, "img")
        #expect(try t.home.clone("img", to: "test-a", testOwner: .current).meta.testOwner == .current)
        #expect(try t.home.open(.vms, "test-a").meta.testOwner == .current)
        // A copy of it belongs to whoever made the copy.
        #expect(try t.home.clone("test-a", to: "mine").meta.testOwner == nil)
        #expect(try t.home.makeImage("test-a", name: "img2").meta.testOwner == nil)
    }

    @Test func identityRules() throws {
        let ecid: UInt64 = 0x1122334455667788
        try t.add(.images, "old", ecid: ecid); try t.add(.images, "new", model: v2Model, ecid: ecid)
        func made(_ source: String, _ name: String, _ c: IdentityChoice) throws -> UInt64? {
            let b = try t.home.clone(source, to: name, identity: c)
            #expect(b.config.macAddress != "02:00:00:00:00:01")
            #expect(b.config.hardwareModel == (try t.home.open(.images, source)).config.hardwareModel)
            return MachineIdentity.ecid(b.config.machineIdentifier)
        }
        #expect(try made("old", "a", .automatic) == ecid)
        #expect(try made("old", "b", .new) != ecid)
        #expect(try made("old", "c", .ecid(7)) == 7)
        #expect(try made("new", "d", .automatic) != ecid)
        #expect(try made("new", "e", .keep) == ecid)
    }

    @Test(arguments: [false, true]) func copiesFilesAndRecordsOrigin(full: Bool) throws {
        try t.add(.images, "base")
        let b = try t.home.clone("base", to: "a", fullCopy: full)
        #expect(try Data(contentsOf: b.disk) == Data("disk".utf8) && Data(contentsOf: b.nvram) == Data("nvram".utf8))
        #expect(b.meta.origin == "base" && b.meta.createdAt != nil)
        #expect(t.home.names(.vms) == ["a"])
    }

    @Test func aSavedStateKeepsWhatItNeeds() throws {
        let a = try t.add(.vms, "a"); try t.add(.images, "plain")
        #expect(t.home.state("a").state == .stopped && a.savedAt == nil)
        try Data("memory".utf8).write(to: a.savedState)
        #expect(t.home.state("a").state == .saved && t.home.list().first { $0.name == "a" }?.savedAt != nil)
        let with = try t.home.clone("a", to: "with"), without = try t.home.clone("a", to: "without", identity: .new, state: false)
        #expect(try Data(contentsOf: with.savedState) == Data("memory".utf8) && with.config == a.config && t.home.state("with").state == .saved)
        #expect(without.savedAt == nil && without.config.macAddress != a.config.macAddress && without.config.machineIdentifier != a.config.machineIdentifier)
        // The original is not touched, and an ECID that would break the state is refused, not dropped.
        #expect(a.savedAt != nil && code { try t.home.clone("a", to: "x", identity: .new) } == .badRequest && code { try t.home.clone("a", to: "x", identity: .ecid(7)) } == .badRequest)
        #expect(try t.home.makeImage("a", name: "img").savedAt != nil && t.home.makeImage("a", name: "img2", state: false).savedAt == nil)
        #expect(try t.home.clone("img", to: "from-image").config == a.config)
        RunRecord(state: .failed, error: ViyError(.vmFailed, "no")).write(a.url)
        #expect(t.home.state("a").state == .failed && t.home.list().first { $0.name == "a" }?.savedAt != nil)
    }

    /// The way out of "one at a time": a copy that boots does not need what the state needs.
    @Test(arguments: [false, true]) func aCopyThatBootsRunsBesideTheOthers(new: Bool) throws {
        let a = try t.add(.vms, "a", model: new ? v2Model : MachineIdentity.v1Model()); try Data().write(to: a.savedState)
        var b = try t.home.clone("a", to: "b"), alone = try t.home.clone("a", to: "alone", state: false)
        let sameECID = try t.home.clone("a", to: "c", identity: .keep, state: false)
        #expect(t.home.runningTwin("b") == nil)
        let first = try t.home.lockForRunning(a); defer { first.release() }
        #expect(t.home.runningTwin("b") == "a" && t.home.runningTwin("alone") == nil)
        #expect { _ = try t.home.lockForRunning(b) } throws: {
            guard let e = $0 as? ViyError else { return false }
            return e.code == .identityInUse && e.message.contains("\"a\" is running") && e.message.contains("one at a time") && e.hint?.contains("viy stop a") == true && e.hint?.contains("viy start b --fresh") == true && e.hint?.contains("UDID") == new
        }
        let second = try t.home.lockForRunning(b, fresh: true); defer { second.release() }
        let before = b.config
        #expect(t.home.takeOwnIdentity(&b) && b.config.macAddress != before.macAddress && (b.config.machineIdentifier != before.machineIdentifier) == new)
        // Not written yet: until macOS runs, the state may still be needed.
        #expect(try t.home.open(.vms, "b").config == before)
        #expect(!t.home.takeOwnIdentity(&alone))
        // An ECID that somebody kept on purpose is no matter of a state.
        if new { #expect(code { _ = try t.home.lockForRunning(sameECID, fresh: true) } == .identityInUse) }
    }

    /// Most disks of a Mac don't tell capital letters from small ones.
    @Test func aVMIsNotItsOwnTwin() throws {
        _ = try t.add(.vms, "work")
        guard var b = try? t.home.open(.vms, "Work") else { return }
        let lock = try t.home.lockForRunning(b, fresh: true); defer { lock.release() }
        #expect(!t.home.takeOwnIdentity(&b))
    }

    @Test func copiesOfOneStateDoNotRunTogether() throws {
        let a = try t.add(.vms, "a"); try Data().write(to: a.savedState)
        let b = try t.home.clone("a", to: "b"), c = try t.home.clone("a", to: "c", state: false)
        let first = try t.home.lockForRunning(a)
        #expect(code { _ = try t.home.lockForRunning(b) } == .identityInUse)
        let other = try t.home.lockForRunning(c)
        other.release(); first.release()
        for _ in 0..<50 where VMLock.isHeld(a.url) { usleep(10_000) }
        try t.home.lockForRunning(b).release()
    }

    @Test func refusesRunningSourceAndTakenName() throws {
        let b = try t.add(.vms, "run"); try t.add(.vms, "taken")
        let lock = try VMLock(b.url, .exclusive)
        #expect(code { try t.home.clone("run", to: "x") } == .vmInUse)
        lock.release()
        #expect(code { try t.home.clone("taken", to: "run") } == .vmExists)
    }

    @Test func failureLeavesNothing() throws {
        let b = try t.add(.images, "base"); try FileManager.default.removeItem(at: b.nvram)
        #expect(code { try t.home.clone("base", to: "a") } == .internalError)
        #expect(try FileManager.default.contentsOfDirectory(atPath: t.home.folder(.vms).path) == [])
    }

    @Test func aVMAndAnImageHaveDifferentNames() throws {
        try t.add(.vms, "a"); var i = try t.add(.images, "img")
        #expect(code { _ = try t.home.target(.vms, "IMG") } == .vmExists && code { _ = try t.home.target(.images, "a") } == .vmExists)
        // Such as a folder of VMs from elsewhere may bring.
        try t.add(.vms, "img")
        #expect(code { try t.home.clone("img", to: "b") } == .badRequest)
        i.meta.origin = "the image"; i.meta.extras = { var e = VMExtras(); e.shares = [SharedFolder(name: "all", path: "/", writable: true)]; return e }(); try i.save()
        let b = try t.home.clone("img", from: .images, to: "b")
        #expect(b.meta.extras?.shares == nil, "an image has none of its own")
    }

    /// `ls` of a VM from somebody else may show a link.
    @Test func framesOfAFrozenPictureStayInTheVM() throws {
        let files = FileManager.default, a = try t.add(.vms, "a"), mine = t.home.url.appending(path: "mine")
        for n in ["a", "b", "2020", "c", "d", "e", "f", "g"] { try files.createDirectory(at: mine.appending(path: n), withIntermediateDirectories: true) }
        try files.createSymbolicLink(at: a.frozen, withDestinationURL: mine)
        #expect(throws: (any Error).self) { try FrozenPictures.folder(for: a, now: .now) }
        try t.home.deleteVM("a")
        #expect(try files.contentsOfDirectory(atPath: mine.path).count == 8)
    }

    @Test func deletesOnlyStoppedVMs() throws {
        let b = try t.add(.vms, "a"); try t.add(.images, "img")
        let lock = try VMLock(b.url, .exclusive)
        #expect(code { try t.home.deleteVM("a") } == .vmInUse)
        lock.release()
        try t.home.deleteVM("a")
        #expect(try FileManager.default.contentsOfDirectory(atPath: t.home.folder(.vms).path) == [])
        #expect(code { try t.home.deleteVM("img") } == .vmNotFound)
    }

    /// It is a test that mostly sees a picture stand still, and it deletes its VM right after.
    @Test func whatWasKeptAboutAFrozenPictureOutlivesTheVM() throws {
        let files = FileManager.default, a = try t.add(.vms, "a"), b = try t.add(.vms, "b")
        for n in 0..<7 { try Data("\(n)".utf8).write(to: FrozenPictures.folder(for: a, now: Date(timeIntervalSince1970: Double(n) * 60)).appending(path: "about.txt")) }
        #expect(try files.contentsOfDirectory(atPath: a.frozen.path).sorted() == (2...6).map { "1970-01-01T000\($0)00Z" })
        _ = try FrozenPictures.folder(for: b, now: Date(timeIntervalSince1970: 150))
        // A copy has a history of its own.
        #expect(try !files.fileExists(atPath: t.home.clone("a", to: "c").frozen.path))
        for n in ["a", "b", "c"] { try t.home.deleteVM(n) }
        let left = try files.contentsOfDirectory(atPath: t.home.frozenFolder.path).sorted()
        #expect(left == ["1970-01-01T000200Z-a", "1970-01-01T000230Z-b"] + (3...6).map { "1970-01-01T000\($0)00Z-a" })
        #expect(try String(contentsOf: t.home.frozenFolder.appending(path: "1970-01-01T000600Z-a/about.txt"), encoding: .utf8) == "6")
        // Of all that are gone the last thirty are kept.
        for n in 0..<8 {
            let vm = try t.add(.vms, "d\(n)")
            for m in 0..<4 { _ = try FrozenPictures.folder(for: vm, now: Date(timeIntervalSince1970: Double(1000 + n * 10 + m))) }
            try t.home.deleteVM(vm.name)
        }
        let last = try files.contentsOfDirectory(atPath: t.home.frozenFolder.path)
        #expect(last.count == 30 && !last.contains("1970-01-01T000300Z-a"))
    }

    @Test func theProcessesOfAVMAreFoundAmongThoseOfLaunchd() {
        // Shortened; the numbers at the end are made up.
        let said = """
        pid/73441 = {
        \ttype = pid
        \tservices = {
        \t\t       0      - \tcom.apple.audio.AudioComponentRegistrar
        \t\t   77870      - \tcom.apple.gpusw.ParavirtualizedGraphicsGPUTask.AFF6CF7A-0000-0000-0000-000000000001
        \t\t   73587     -9 \tcom.apple.gpusw.ParavirtualizedGraphicsGPUTask.62824DD2-0000-0000-0000-000000000002
        \t\t       0      - \tcom.apple.gpusw.ParavirtualizedGraphicsGPUTask
        \t\t       0    M   D   com.apple.gpusw.ParavirtualizedGraphicsGPUTask
        \t\t       0      0 \tcom.apple.gpusw.ParavirtualizedGraphicsGPUTask.11111111-0000-0000-0000-000000000003
        \t}
        """
        #expect(VMProcesses.find("com.apple.gpusw.ParavirtualizedGraphicsGPUTask", in: said) == [73587, 77870])
        #expect(VMProcesses.find("com.apple.Virtualization.VirtualMachine", in: said) == [])
        // This one runs no VM.
        #expect(VMProcesses(runner: getpid()) == nil)
    }

    @Test func theSocketOfAKilledRunnerGoesWithItsVM() throws {
        let a = try t.add(.vms, "a"), others = try ["a", "b"].map { try t.home.socketURL($0) }
        try FileManager.default.createDirectory(at: others[0].deletingLastPathComponent(), withIntermediateDirectories: true)
        for s in others { try Data().write(to: s) }
        // The one that runs keeps it.
        let lock = try VMLock(a.url, .exclusive)
        #expect(code { try t.home.deleteVM("a") } == .vmInUse)
        lock.release()
        #expect(others.map { FileManager.default.fileExists(atPath: $0.path) } == [true, true])
        try t.home.deleteVM("a")
        #expect(others.map { FileManager.default.fileExists(atPath: $0.path) } == [false, true])
        try FileManager.default.removeItem(at: others[1])
    }
}

@Suite struct ProgramsTests {
    @Test func besideAndInTheBundle() {
        func at(_ part: String, _ here: String) -> String { Programs.find(part, from: URL(filePath: here)).path }
        #expect(at("viy-ocr", "/x/build") == "/x/build/viy-ocr" && at("guest-tools/ViyGuestTools.app", "/x/build") == "/x/build/guest-tools/ViyGuestTools.app")
        for here in ["/A/ViyVM.app/Contents/MacOS", "/A/ViyVM.app/Contents/Helpers/ViyVM Runner.app/Contents/MacOS"] {
            #expect(at("viy", here) == "/A/ViyVM.app/Contents/Helpers/ViyVM Runner.app/Contents/MacOS/viy")
            #expect(at("viy-ocr", here) == "/A/ViyVM.app/Contents/Helpers/viy-ocr")
            #expect(at("ViyGuestTools.img", here) == "/A/ViyVM.app/Contents/Resources/ViyGuestTools.img")
        }
    }
}
