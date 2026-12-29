import Foundation
import Testing
@testable import ViyImageBuilder
@testable import ViyCore
import ViyProtocol

@Suite struct ImportTests {
    private let files = FileManager.default
    private func temporary() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "viy-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
    }
    private func failure(_ body: () throws -> Void) -> ViyError? { do { try body(); return nil } catch { return error as? ViyError } }

    /// As Tart leaves it: no `lock`, no `viy.json`.
    private func tart(_ folder: URL) throws {
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let c = VMConfig(hardwareModel: MachineIdentity.v1Model(), machineIdentifier: MachineIdentity.identifier(ecid: 7), macAddress: "02:00:00:00:00:01", cpuCount: 4, cpuCountMin: 2, memorySize: 1 << 33, memorySizeMin: 1 << 32)
        try JSONEncoder().encode(c.raw).write(to: folder.appending(path: "config.json"))
        for f in ["disk.img", "nvram.bin"] { try Data(f.utf8).write(to: folder.appending(path: f)) }
    }
    /// As VirtualBuddy leaves it, written after its source (`VBVirtualMachine`, `VBMacConfiguration`): there was no real one to take.
    private func buddy(_ folder: URL, _ hardware: [String: Any]?, disk: String = "Disk.img") throws {
        try files.createDirectory(at: folder.appending(path: ".vbdata"), withIntermediateDirectories: true)
        try MachineIdentity.v1Model().write(to: folder.appending(path: "HardwareModel")); try MachineIdentity.identifier(ecid: 7).write(to: folder.appending(path: "MachineIdentifier"))
        for f in [disk, "AuxiliaryStorage"] { try Data(f.utf8).write(to: folder.appending(path: f)) }
        guard let hardware else { return }
        let all: [String: Any] = ["version": 0, "systemType": "mac", "hardware": hardware, "sharedFolders": [], "guestAdditionsEnabled": true]
        try PropertyListSerialization.data(fromPropertyList: all, format: .binary, options: 0).write(to: folder.appending(path: ".vbdata/Config.plist"))
    }
    private func screen(_ width: Int, _ height: Int, _ ppi: Int) -> [String: Any] { ["id": UUID().uuidString, "name": "Default", "width": width, "height": height, "pixelsPerInch": ppi] }
    /// Everything there is to see of a folder: names, sizes, times, modes, contents.
    private func look(_ folder: URL) throws -> [String] {
        try files.subpathsOfDirectory(atPath: folder.path).sorted().map { n in
            var s = stat(); lstat(folder.appending(path: n).path, &s)
            return "\(n) \(s.st_ino) \(s.st_size) \(s.st_mode) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec) \(s.st_ctimespec.tv_nsec) \((try? Data(contentsOf: folder.appending(path: n)))?.hashValue ?? 0)"
        }
    }

    @Test func theOriginalStaysAsItIs() throws {
        let root = try temporary(); defer { try? files.removeItem(at: root) }
        let home = Home(url: root.appending(path: "home")), a = root.appending(path: "a"), b = root.appending(path: "b.vbvm")
        try tart(a); try buddy(b, ["cpuCount": 6])
        for (n, f) in [("one", a), ("two", b)] {
            let before = try look(f)
            try home.importImage(f, name: n)
            #expect(try look(f) == before && !before.contains { $0.hasPrefix("lock") })
        }
        #expect(home.names(.images) == ["one", "two"])
    }

    @Test func alsoAFolderThatNobodyMayWriteInto() throws {
        let root = try temporary(), a = root.appending(path: "a")
        defer { chmod(a.path, 0o755); for f in ["disk.img", "nvram.bin"] { chflags(a.appending(path: f).path, 0) }; try? files.removeItem(at: root) }
        try tart(a)
        for f in ["disk.img", "nvram.bin", "config.json"] { chmod(a.appending(path: f).path, 0o444) }
        chflags(a.appending(path: "disk.img").path, UInt32(UF_IMMUTABLE)); chmod(a.path, 0o555)
        let home = Home(url: root.appending(path: "home")), image = try home.importImage(a, name: "one")
        // A copy that can't be changed would not start.
        for f in [image.disk, image.nvram] { let h = try FileHandle(forUpdating: f); try h.close() }
        let vm = try home.clone("one", to: "vm")
        try FileHandle(forUpdating: vm.disk).close()
    }

    /// Tart locks config.json with fcntl, macOS the disk of whatever runs. A process has no conflict with its own fcntl locks, so another one holds it.
    @Test(arguments: ["config.json", "disk.img", "nvram.bin"]) func aVMThatRunsIsNotCopied(_ file: String) throws {
        let root = try temporary(); defer { try? files.removeItem(at: root) }
        let home = Home(url: root.appending(path: "home")), a = root.appending(path: "a"); try tart(a)
        let other = Process(), out = Pipe(), into = Pipe()
        other.executableURL = URL(filePath: "/usr/bin/perl")
        // struct flock of macOS: start, length, pid, type (3 is F_WRLCK), whence. 8 is F_SETLK.
        other.arguments = ["-e", "open(F,'+<',$ARGV[0]); my $l=pack('qqiss',0,0,0,3,0); fcntl(F,8,$l) or die; $|=1; print 'x'; <STDIN>", a.appending(path: file).path]
        other.standardOutput = out; other.standardInput = into; try other.run()
        #expect(out.fileHandleForReading.readData(ofLength: 1) == Data("x".utf8))
        let e = failure { try home.importImage(a, name: "one") }
        #expect(e?.code == .vmInUse && home.names(.images).isEmpty)
        try into.fileHandleForWriting.close(); other.waitUntilExit()
        try home.importImage(a, name: "one")
    }

    @Test func aVMOfViyVMIsProtectedByItsOwnLock() throws {
        let root = try temporary(); defer { try? files.removeItem(at: root) }
        let home = Home(url: root.appending(path: "home")), a = root.appending(path: "a"); try tart(a)
        let running = try VMLock(a, .exclusive)
        #expect(failure { try home.importImage(a, name: "one") }?.code == .vmInUse)
        running.release()
        try home.importImage(a, name: "one")
    }

    @Test func aStartDuringTheCopyIsNoticed() throws {
        let root = try temporary(); defer { try? files.removeItem(at: root) }
        let a = root.appending(path: "a"); try tart(a)
        let vm = try VMBundle(url: a), lock = try SourceLock(vm)
        try lock.check(vm)
        let started = try VMLock(a, .exclusive); defer { started.release() }
        #expect(failure { try lock.check(vm) }?.code == .vmInUse)
    }

    @Test func virtualBuddyTellsItsHardware() throws {
        let root = try temporary(); defer { try? files.removeItem(at: root) }
        let home = Home(url: root.appending(path: "home"))
        func imported(_ hardware: [String: Any]?) throws -> VMSettings {
            let n = "v\(UUID().uuidString.prefix(8))", f = root.appending(path: "\(n).vbvm")
            try buddy(f, hardware)
            let b = try home.importImage(f, name: n)
            #expect(b.meta.origin == n)
            return VMSettings(b)
        }
        // The one from the report: 2560×1664 pixels of 218 ppi are 1280×832 points.
        var s = try imported(["cpuCount": 6, "memorySize": UInt64(12) << 30, "displayDevices": [screen(2560, 1664, 218)]])
        #expect(s.cpus == 6 && s.memoryGB == 12 && s.display == ScreenSize(1280, 832) && s.retina)
        s = try imported(["cpuCount": 4, "memorySize": UInt64(8) << 30, "displayDevices": [screen(1920, 1080, 125), screen(800, 600, 80)]])
        #expect(s.display == ScreenSize(1920, 1080) && !s.retina)
        s = try imported(["displayDevices": [screen(2560, 1440, 144)]])
        #expect(s.display == ScreenSize(1280, 720) && s.retina)
        // The usual screen of VirtualBuddy: 960×540 points are too few for ViyVM, so it keeps the pixels.
        s = try imported(["displayDevices": [screen(1920, 1080, 144)]])
        #expect(s.display == ScreenSize(1920, 1080) && !s.retina)
        // What can't be read keeps the usual value, and the rest is still taken.
        s = try imported(["cpuCount": "many", "memorySize": UInt64(1) << 60, "displayDevices": [screen(1, 1, 218)]])
        #expect(s.cpus == 4 && s.memoryGB == 8 && s.display == ScreenSize(1280, 800) && !s.retina)
        s = try imported(["cpuCount": 1, "memorySize": UInt64(2) << 30])
        #expect(s.cpus == 1 && s.memoryGB == 2 && s.display == ScreenSize(1280, 800))
        #expect(try imported(nil).cpus == 4)
    }

    @Test func oneThatIsOnlySuspendedIsNotCopied() throws {
        let root = try temporary(); defer { try? files.removeItem(at: root) }
        let home = Home(url: root.appending(path: "home")), a = root.appending(path: "a"); try tart(a)
        try Data().write(to: a.appending(path: "state.vzvmsave"))
        #expect(failure { try home.importImage(a, name: "one") }?.message.contains("not shut down") == true && home.names(.images).isEmpty)
    }

    /// A lock that can't be had proves nothing.
    @Test(arguments: ["lock", "config.json"]) func whatCannotBeLockedIsNotCopied(_ file: String) throws {
        let root = try temporary(); defer { try? files.removeItem(at: root) }
        let a = root.appending(path: "a"); try tart(a)
        let vm = try VMBundle(url: a); if file == "lock" { try Data().write(to: a.appending(path: file)) }
        chmod(a.appending(path: file).path, 0)
        let e = failure { try Home.copy(vm, to: root.appending(path: "b"), foreign: true) }
        #expect(e?.code == .badVM && e?.message.contains(file) == true && e?.hint?.contains("import the copy") == true)
        #expect(!files.fileExists(atPath: root.appending(path: "b").path))
    }

    @Test func onlyTheSameImageIsReplaced() throws {
        let root = try temporary(); defer { try? files.removeItem(at: root) }
        let home = Home(url: root.appending(path: "home")), a = root.appending(path: "a"); try tart(a)
        let image = try home.importImage(a, name: "one"), itself = image.url.fileID, next = home.folder(.images).appending(path: ".partial-x")
        func prepare() throws { try Home.copy(image, to: next); try Data("new".utf8).write(to: next.appending(path: "mark")) }
        try prepare()
        try home.delete(.images, "one"); #expect(failure { try home.replace(image, itself, with: next) }?.message.contains("deleted or replaced") == true)
        try home.importImage(a, name: "one")
        let other = image.url.fileID
        #expect(failure { try home.replace(image, itself, with: next) }?.code == .vmExists && image.url.fileID == other)
        try home.replace(image, other, with: next)
        #expect(files.fileExists(atPath: image.url.appending(path: "mark").path))
    }

    @Test func theListTellsWhetherThereAreGuestTools() throws {
        let root = try temporary(); defer { try? files.removeItem(at: root) }
        let home = Home(url: root.appending(path: "home")), a = root.appending(path: "a"); try tart(a)
        var b = try home.importImage(a, name: "one")
        #expect(home.list().map(\.tools) == [.unknown] && home.list().map(\.state) == ["ready"])
        b.meta.toolsVersion = "0.1.0"; try b.save()
        try home.clone("one", from: .images, to: "vm")
        #expect(home.list().map(\.tools) == [.installed, .installed])
    }

    @Test func aDiskInAnotherFormatIsToldSo() throws {
        let root = try temporary(); defer { try? files.removeItem(at: root) }
        let f = root.appending(path: "new.vbvm"); try buddy(f, nil, disk: "Disk.asif")
        let e = failure { try Home(url: root.appending(path: "home")).importImage(f, name: "a") }
        #expect(e?.code == .badVM && e?.message.contains("Disk.asif") == true && e?.hint?.contains("diskutil image create from --format RAW Disk.asif Disk.img") == true)
    }

    @Test func theStepsByHandAreWhole() {
        let steps = Home.toolsByHand("work")
        #expect(steps[0] == "viy clone work work-tools" && steps[1].hasPrefix("viy start work-tools --window --disk ") && steps[1].hasSuffix("ViyGuestTools.img"))
        #expect(steps.count == 5 && steps[4] == "viy image make work-tools work-with-tools")
        #expect(throws: Never.self) { try Home.check(name: Home.importVM(String(repeating: "x", count: 64))) }
    }
}

@Suite struct GivenUserTests {
    private let secret = "hunter-2-secret"
    private func home() throws -> Home { let u = FileManager.default.temporaryDirectory.appending(path: "viy-user-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return Home(url: u) }
    private func options() -> BuildOptions { BuildOptions(release: Release.all[0]) }

    @Test func oneFromStandardInputIsKeptOnlyInTheCredentials() throws {
        let home = try home(), store = InMemoryCredentialStore(); defer { try? FileManager.default.removeItem(at: home.url) }
        let user = GuestAccount(user: "me", password: Secret(secret), fullName: "My Name")
        _ = try Builder(new: "v", options(), user: user, home: home, store: store)
        let kept = try GuestAccount(#require(store.read("macos:v")), named: "macos:v")
        #expect(kept.user == "me" && kept.password == user.password && kept.fullName == "My Name")
        #expect(try !String(contentsOf: home.buildsFolder.appending(path: "v/build.json"), encoding: .utf8).contains(secret))
        // Lost before the machine has the user: it can't be made up again as one that ViyVM chose.
        try store.remove("macos:v")
        #expect { _ = try Builder(existing: "v", home: home, store: store).run() } throws: { ($0 as? ViyError)?.code == .credentialNotFound }
        store.write("macos:v", user.credential)
        // Nobody can tell whether it is still the same, so it stays, and whoever gives the build up is told.
        let b = try Builder(existing: "v", home: home, store: store)
        #expect(b.accountLeft == "macos:v")
        try b.discard()
        #expect(store.read("macos:v") == user.credential && home.builds().isEmpty)
    }

    @Test func onlyTheAccountThatViyVMMadeGoesWithABuild() throws {
        let home = try home(); defer { try? FileManager.default.removeItem(at: home.url) }
        // Also one that ViyVM made and somebody has given rules.
        var ruled = GuestAccount.made().credential; ruled.fields["fullName"] = nil; #expect(GuestAccount.isMade(ruled)); ruled.confirm = true
        for mine in [nil, Credential(fields: ["login": Secret("viy"), "password": Secret(secret)]), ruled] {
            let store = InMemoryCredentialStore()
            var b = try Builder(new: "v", options(), home: home, store: store)
            #expect(store.read("macos:v").map(GuestAccount.isMade) == true && b.accountLeft == nil)
            if let mine { store.write("macos:v", mine); b = try Builder(existing: "v", home: home, store: store) }
            try b.discard()
            #expect(store.read("macos:v") == mine)
        }
    }

    @Test func oneThatIsThereStays() throws {
        let home = try home(), mine = Credential(fields: ["login": Secret("a"), "password": Secret("b")]), store = InMemoryCredentialStore(["macos:v": mine]); defer { try? FileManager.default.removeItem(at: home.url) }
        #expect { _ = try Builder(new: "v", options(), user: GuestAccount(user: "me", password: Secret(secret)), home: home, store: store) } throws: { !"\($0)".contains(secret) && ($0 as? ViyError)?.hint?.contains("viy credentials remove macos:v") == true }
        #expect(store.read("macos:v") == mine && home.builds().isEmpty)
    }

    @Test func anotherAccountIsUsedByItsName() throws {
        let home = try home(), store = InMemoryCredentialStore(["work": Credential(fields: ["login": Secret("a"), "password": Secret("b")]), "half": Credential(fields: ["login": Secret("a")])]); defer { try? FileManager.default.removeItem(at: home.url) }
        var o = options(); o.accountName = "work"
        _ = try Builder(new: "v", o, home: home, store: store)
        #expect(store.read("macos:v") == nil && home.builds()[0].record.options.accountName == "work" && !home.builds()[0].record.madeAccount)
        try Builder(existing: "v", home: home, store: store).discard()
        #expect(store.read("work") != nil)
        for n in ["nobody", "half"] { o.accountName = n; #expect(throws: ViyError.self) { _ = try Builder(new: "w", o, home: home, store: store) } }
    }

    @Test func aFileThatOthersCanReadIsToldOf() throws {
        let home = try home(), f = home.url.appending(path: "user.json"); defer { try? FileManager.default.removeItem(at: home.url) }
        try Data(#"{"user": "me", "password": "\#(secret)"}"#.utf8).write(to: f)
        chmod(f.path, 0o644)
        let w = try #require(GuestAccount.warning(f))
        #expect(w.contains("chmod 600") && !w.contains(secret))
        chmod(f.path, 0o600); #expect(GuestAccount.warning(f) == nil)
        #expect { _ = try GuestAccount(json: Data(#"{"user": "me", "password": 5, "x": "\#(secret)"}"#.utf8), from: "standard input") } throws: { "\($0)".contains("standard input") && !"\($0)".contains(secret) }
    }
}

@Suite struct UnfinishedTests {
    private func home() throws -> Home { let u = FileManager.default.temporaryDirectory.appending(path: "viy-unfinished-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return Home(url: u) }
    private func error(_ body: () throws -> Void) -> ViyError? { do { try body(); return nil } catch { return error as? ViyError } }

    @Test func itsNameTellsHowToFollowIt() throws {
        let home = try home(); defer { try? FileManager.default.removeItem(at: home.url) }
        var o = BuildOptions(release: Release.all[0]); o.machine = NewMachine(automatic: true)
        let b = try Builder(new: "v", o, home: home, store: InMemoryCredentialStore())
        #expect(b.follow.joined(separator: "\n").contains("viy list") && b.follow.contains { $0.contains("viy show build-v") } && b.follow.contains { $0.contains("tail -f ") && $0.contains("builds/v/build.log") })
        let folder = home.buildsFolder.appending(path: "v"); var r = try #require(BuildRecord.read(folder))
        // Stopped.
        r.stage = .install; r.progress = 0.4; try r.write(folder)
        var e = error { _ = try home.open(.vms, "v") }
        #expect(e?.code == .vmNotFound && e?.message.contains("stopped at \"installing macOS\"") == true && e?.hint?.contains("viy create v --continue") == true)
        let lock = try VMLock(folder, .exclusive); defer { lock.release() }
        // Every way to it: state, screenshot, stop, delete, start, clone.
        for body: () throws -> Void in [{ _ = try home.open(.vms, "v") }, { _ = try VMClient(home: home, vm: "v") }, { try home.stop("v") }, { try home.deleteVM("v") }, { try home.start("v", executable: URL(filePath: "/x")) }, { try home.clone("v", to: "w") }] {
            e = error(body)
            #expect(e?.code == .vmNotFound && e?.message == "\"v\" is still being made: installing macOS, 40%." && e?.hint?.contains("viy list") == true && e?.hint?.contains("From the first start") == true)
        }
        // Its VM is there.
        r.stage = .tools; r.progress = nil; try r.write(folder)
        let vm = home.folder(.vms).appending(path: "build-v")
        try FileManager.default.createDirectory(at: vm, withIntermediateDirectories: true); try Data("{}".utf8).write(to: vm.appending(path: "config.json"))
        #expect(error { _ = try home.open(.vms, "v") }?.hint?.contains("viy show build-v") == true)
        #expect(error { _ = try home.open(.vms, "other") }?.message == "No VM named \"other\".")
    }

    @Test func aPersonSetsUpWithoutAVMToLookAt() throws {
        let home = try home(); defer { try? FileManager.default.removeItem(at: home.url) }
        var o = BuildOptions(release: Release.all[0]); o.machine = NewMachine()
        let b = try Builder(new: "v", o, home: home, store: InMemoryCredentialStore())
        #expect(!b.follow.contains { $0.contains("build-v ") })
        let lock = try VMLock(home.buildsFolder.appending(path: "v"), .exclusive); defer { lock.release() }
        #expect(error { _ = try home.open(.vms, "v") }?.hint == "How far it is: viy list.")
    }

    @Test func theLogTellsTheStages() throws {
        let home = try home(); defer { try? FileManager.default.removeItem(at: home.url) }
        let file = home.url.appending(path: "no.ipsw"); try Data("not an ipsw".utf8).write(to: file)
        var o = BuildOptions(file: file); o.machine = NewMachine()
        let b = try Builder(new: "v", o, home: home, store: InMemoryCredentialStore())
        #expect(throws: ViyError.self) { try b.run() }
        let log = try String(contentsOf: Builder.log("v", home), encoding: .utf8)
        #expect(log.contains("[1/2] macOS from Apple") && log.contains("failed: "))
    }
}
