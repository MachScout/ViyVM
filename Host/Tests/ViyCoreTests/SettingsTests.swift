import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct SettingsTests {
    let t = TestHome()

    @Test func onlyWhatChangesIsWrittenAndChecked() throws {
        var b = try t.add(.vms, "a")
        b.config.cpuCount = 64; try b.save()
        let before = try Data(contentsOf: b.metaURL)
        try t.home.configure("a") { _ in }
        #expect(try Data(contentsOf: b.metaURL) == before)
        // 64 CPUs came from another Mac; they don't hinder other changes.
        b = try t.home.configure("a") { $0.memoryGB = 6; $0.retina = true; $0.sound = true; $0.network = .off; $0.display = ScreenSize(1440, 900) }
        #expect(b.config.cpuCount == 64 && b.config.memorySize == 6 << 30 && b.config.display == (1440, 900))
        #expect(try t.home.open(.vms, "a").meta.extras == b.meta.extras && b.meta.extras?.network == .off && b.meta.extras?.retina == true)
        b = try t.home.configure("a") { $0.retina = false; $0.sound = false; $0.network = .usual }
        #expect(b.meta.extras == nil, "as if nothing had ever been set")
        for bad in [{ $0.cpus = 65 }, { $0.cpus = 1 }, { $0.memoryGB = 1 }, { $0.memoryGB = 4000 }, { $0.display = ScreenSize(100, 100) }, { $0.mac = "x" },
                    { $0.shares = [SharedFolder(name: "x", path: "/none/such")] }, { $0.retina = true; $0.display = ScreenSize(5000, 3000) }] as [(inout VMSettings) -> Void] {
            #expect(code { try t.home.configure("a", bad) } == .badRequest)
        }
        #expect(try t.home.open(.vms, "a").config == b.config)
    }

    /// Whoever can write there can give itself any folder, and other rules.
    @Test func filesOfViyVMAreNotSharedForWriting() throws {
        try t.add(.vms, "a"); let h = t.home.url, files = FileManager.default, mine = h.deletingLastPathComponent().appending(path: "viy-share-\(UUID().uuidString.prefix(8))")
        try files.createDirectory(at: mine.appending(path: "in"), withIntermediateDirectories: true); defer { try? files.removeItem(at: mine) }
        func share(_ url: URL, _ writable: Bool) -> ViyError.Code? { code { try t.home.configure("a", support: t.support) { $0.shares = [SharedFolder(url, writable: writable, besides: [])] } } }
        for u in [h, h.appending(path: "vms"), h.appending(path: "vms/a"), h.deletingLastPathComponent()] { #expect(share(u, true) == .badRequest, "\(u.path)") }
        #expect(share(h, false) == nil && share(mine, true) == nil)
        // A link that was put in its place after it was shared.
        let s = SharedFolder(mine.appending(path: "in"), writable: true, besides: [])
        try t.home.check(shares: [s], of: "a")
        try files.removeItem(at: mine.appending(path: "in")); try files.createSymbolicLink(at: mine.appending(path: "in"), withDestinationURL: h)
        #expect(code { try t.home.check(shares: [s], of: "a") } == .badRequest)
    }

    @Test func aRunningOrSavedMachineIsLeftAlone() throws {
        let b = try t.add(.vms, "a"), lock = try VMLock(b.url, .exclusive)
        #expect(code { try t.home.configure("a") { $0.cpus = 2 } } == .vmInUse); lock.release()
        try Data("s".utf8).write(to: b.savedState)
        #expect(code { try t.home.configure("a") { $0.cpus = 2 } } == .badRequest)
        try t.home.configure("a") { _ in }
        let same = VMSettings(try t.home.open(.vms, "a"))
        #expect(FileManager.default.fileExists(atPath: b.savedState.path) && same.cpus == 4)
        // A change that can't be made does not cost the state.
        #expect(code { try t.home.configure("a", discardState: true) { $0.memoryGB = 1 } } == .badRequest && FileManager.default.fileExists(atPath: b.savedState.path))
        try t.home.configure("a", discardState: true) { $0.cpus = 2 }
        let after = VMSettings(try t.home.open(.vms, "a"))
        #expect(!FileManager.default.fileExists(atPath: b.savedState.path) && after.cpus == 2)
    }

    @Test func imagesDoNotKeepSharedFolders() throws {
        try t.add(.vms, "a")
        let b = try t.home.configure("a", support: t.support) { $0.shares = [SharedFolder(t.home.url, besides: [])]; $0.sound = true }
        try Data("s".utf8).write(to: b.savedState)
        let copy = try t.home.clone("a", to: "b"), image = try t.home.makeImage("a", name: "img")
        #expect(copy.meta.extras == b.meta.extras && copy.savedAt != nil)
        #expect(image.meta.extras?.shares == nil && image.meta.extras?.sound == true && image.savedAt == nil, "the state fits only with the folders")
        #expect(SharedFolder(URL(filePath: "/x/Projects"), besides: [SharedFolder(name: "projects", path: "/y/projects")]).name == "Projects 2")
    }

    // MARK: The disk

    /// A disk as macOS makes it: a system partition, the main one and recovery behind it.
    private func makeDisk(_ url: URL, blocks: Int64) throws -> (main: Int64, recovery: ClosedRange<Int64>) {
        let rows: [(UUID, Int64, Int64)] = [(UUID(uuidString: "69646961-6700-11AA-AA11-00306543ECAC")!, 40, 1063), (DiskTable.apfs, 1064, blocks - 5033), (DiskTable.recovery, blocks - 5032, blocks - 33 - 1)]
        var table = Data(count: 128 * 128)
        func turned(_ u: UUID) -> Data { var d = withUnsafeBytes(of: u.uuid) { Data($0) }; d = Data([3, 2, 1, 0, 5, 4, 7, 6].map { d[$0] }) + d[8...]; return d }
        for (i, r) in rows.enumerated() { table.replaceSubrange(i * 128..<i * 128 + 16, with: turned(r.0)); table.put(i * 128 + 32, UInt64(r.1)); table.put(i * 128 + 40, UInt64(r.2)) }
        var h = Data(count: 512); h.replaceSubrange(0..<8, with: Data("EFI PART".utf8))
        h.put(12, UInt32(92)); h.put(24, UInt64(1)); h.put(32, UInt64(blocks - 1)); h.put(48, UInt64(blocks - 34)); h.put(72, UInt64(2)); h.put(80, UInt32(128)); h.put(84, UInt32(128)); h.put(88, DiskTable.checksum(table))
        h.put(16, DiskTable.checksum(h.prefix(92)))
        var first = Data(count: 512); first[450] = 0xEE; first.put(458, UInt32(blocks - 1))
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let f = try FileHandle(forUpdating: url); defer { try? f.close() }
        try f.truncate(atOffset: UInt64(blocks * 512))
        for (at, d) in [(0, first), (512, h), (1024, table), (1064 * 512, Data("main".utf8)), (rows[2].1 * 512, Data("recovery begins".utf8)), (rows[2].2 * 512, Data("recovery ends".utf8))] as [(Int64, Data)] { try f.seek(toOffset: UInt64(at)); try f.write(contentsOf: d) }
        return (1064, rows[2].1...rows[2].2)
    }

    @Test func recoveryMovesToTheNewEnd() throws {
        #expect(DiskTable.checksum("123456789".utf8) == 0xCBF43926)
        let url = t.home.url.appending(path: "d.img"), blocks: Int64 = 40_000, size: Int64 = 30_000 * 4096
        let old = try makeDisk(url, blocks: blocks)
        #expect(throws: ViyError.self) { try DiskTable.grow(url, to: blocks * 512 + 4096) }
        try DiskTable.grow(url, to: size)
        let f = try FileHandle(forReadingFrom: url); defer { try? f.close() }
        func read(_ block: Int64, _ n: Int) throws -> Data { try f.seek(toOffset: UInt64(block * 512)); return try f.read(upToCount: n) ?? Data() }
        let all = size / 512, h = try read(1, 512), back = try read(all - 1, 512), table = try read(2, 128 * 128)
        #expect(try f.seekToEnd() == UInt64(size))
        for (x, me, other, at) in [(h, Int64(1), all - 1, Int64(2)), (back, all - 1, Int64(1), all - 33)] {
            var bare = x; bare.put(16, UInt32(0))
            #expect(DiskTable.checksum(bare.prefix(92)) == x.number(16, UInt32.self) && x.number(88, UInt32.self) == DiskTable.checksum(table))
            #expect(x.number(24, UInt64.self) == UInt64(me) && x.number(32, UInt64.self) == UInt64(other) && x.number(72, UInt64.self) == UInt64(at) && x.number(48, UInt64.self) == UInt64(all - 34))
        }
        #expect(try read(all - 33, 128 * 128) == table)
        let start = Int64(table.number(2 * 128 + 32, UInt64.self)), end = Int64(table.number(2 * 128 + 40, UInt64.self))
        #expect(end - start == old.recovery.upperBound - old.recovery.lowerBound && end <= all - 34 && table.number(128 + 40, UInt64.self) == UInt64(start - 1) && table.number(128 + 32, UInt64.self) == UInt64(old.main))
        #expect(try read(start, 15) == Data("recovery begins".utf8) && read(end, 13) == Data("recovery ends".utf8) && read(old.main, 4) == Data("main".utf8))
        #expect(try read(0, 512).number(458, UInt32.self) == UInt32(all - 1))
        try Data(repeating: 1, count: 4096).write(to: url)
        #expect(throws: ViyError.self) { try DiskTable.grow(url, to: size) }
    }

    @Test func aGrownDiskKeepsTheOldOneUntilItIsTaken() throws {
        var b = try t.add(.vms, "a"); unlink(b.disk.path)
        _ = try makeDisk(b.disk, blocks: 40_000)
        #expect(code { try t.home.growDisk("a", toGB: 64) } == .toolsOutdated)
        b.meta.toolsCan = [Capability.growDisk.rawValue]; try b.save()
        #expect(code { try t.home.growDisk("a", toGB: 0) } == .badRequest)
        #expect(code { try t.home.growDisk("a", toGB: 1, reserve: .max) } == .badRequest)
        // The disk of the Mac that runs these tests may be nearly full.
        try t.home.growDisk("a", toGB: 1, reserve: 0)
        b = try t.home.open(.vms, "a")
        #expect(b.diskSize == 1_000_000_000 / 4096 * 4096 && b.meta.growth?.from == 40_000 * 512 && FileManager.default.fileExists(atPath: b.oldDisk.path))
        #expect(code { try t.home.growDisk("a", toGB: 2, reserve: 0) } == .badRequest)
        let copy = try t.home.clone("a", to: "b")
        #expect(copy.meta.growth != nil && !FileManager.default.fileExists(atPath: copy.oldDisk.path))
        try t.home.takeBackDisk("a")
        b = try t.home.open(.vms, "a")
        #expect(b.diskSize == 40_000 * 512 && b.meta.growth == nil && !FileManager.default.fileExists(atPath: b.oldDisk.path))
        #expect(code { try t.home.takeBackDisk("a") } == .badRequest)
        try t.home.growDisk("a", toGB: 1, reserve: 0); b = try t.home.open(.vms, "a"); try b.endGrowth(kept: true)
        #expect(b.diskSize > 900_000_000 && b.meta.growth == nil && !FileManager.default.fileExists(atPath: b.oldDisk.path))
    }

    @Test func anInterruptedGrowthIsSettled() throws {
        let files = FileManager.default
        for swapped in [false, true] {
            let name = "s\(swapped)"
            var b = try t.add(.vms, name)
            let new = b.url.appending(path: "disk.new.img")
            try Data(repeating: 1, count: swapped ? 20 : 10).write(to: b.disk); try Data(repeating: 1, count: swapped ? 10 : 20).write(to: new)
            b.meta.growth = DiskGrowth(from: 10, to: 20); try b.save()
            try b.settleDisk()
            #expect(!files.fileExists(atPath: new.path) && files.fileExists(atPath: b.oldDisk.path) == swapped && b.diskSize == (swapped ? 20 : 10))
            #expect(try (t.home.open(.vms, name).meta.growth != nil) == swapped)
        }
    }
}
