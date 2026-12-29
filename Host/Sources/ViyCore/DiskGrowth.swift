import Foundation
import ViyProtocol

/// Set from the moment the disk got bigger until macOS in the VM takes the new space.
public struct DiskGrowth: Codable, Equatable, Sendable {
    public var from, to: Int64
    public init(from: Int64, to: Int64) { self.from = from; self.to = to }
}

/// The table of partitions of a macOS disk. After the main partition lies the one for recovery, so that has to move to the new end first.
enum DiskTable {
    static let recovery = UUID(uuidString: "52637672-7900-11AA-AA11-00306543ECAC")!, apfs = UUID(uuidString: "7C3457EF-0000-11AA-AA11-00306543ECAC")!

    /// Works on the file itself, so it is given only a copy. Gives back how far from the end the main partition ends.
    static func grow(_ file: URL, to size: Int64) throws {
        func no(_ why: String) -> ViyError { ViyError(.badVM, "The disk can't be made bigger: \(why).") }
        let fd = open(file.path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { throw no("it can't be opened") }
        defer { close(fd) }
        var info = stat(); fstat(fd, &info)
        func read(_ at: Int64, _ n: Int) throws -> Data {
            var d = Data(count: n)
            guard d.withUnsafeMutableBytes({ pread(fd, $0.baseAddress, n, at) }) == n else { throw no("reading failed") }
            return d
        }
        func write(_ d: Data, _ at: Int64) throws { guard d.withUnsafeBytes({ pwrite(fd, $0.baseAddress, d.count, at) }) == d.count else { throw no("writing failed: \(String(cString: strerror(errno)))") } }

        let header = try read(512, 512)
        guard header.prefix(8) == Data("EFI PART".utf8) else { throw no("it has no table of partitions that ViyVM knows") }
        let headerSize = Int(header.number(12, UInt32.self)), table = Int64(header.number(72, UInt64.self)), count = Int(header.number(80, UInt32.self)), entry = Int(header.number(84, UInt32.self))
        guard (92...512).contains(headerSize), (1...1024).contains(count), (128...4096).contains(entry) else { throw no("its table of partitions is damaged") }
        var entries = try read(table * 512, count * entry)
        guard checksum(entries) == header.number(88, UInt32.self) else { throw no("its table of partitions is damaged") }
        var parts: [(at: Int, type: UUID, first: Int64, last: Int64)] = []
        for i in 0..<count {
            let at = i * entry, first = Int64(entries.number(at + 32, UInt64.self)), last = Int64(entries.number(at + 40, UInt64.self))
            if last > 0 { parts.append((at, entries.uuid(at), first, last)) }
        }
        guard let main = parts.filter({ $0.type == apfs }).max(by: { $0.last - $0.first < $1.last - $1.first }), let end = parts.first(where: { $0.type == recovery }),
              end.first == main.last + 1, parts.allSatisfy({ $0.last <= end.last }) else { throw no("its partitions are not laid out as macOS does it") }

        // The table has a copy at the end of the disk, and behind that a copy of the header.
        let blocks = size / 512, room = Int64((count * entry + 511) / 512), last = blocks - 1 - room - 1, length = end.last - end.first + 1, start = (last - length + 1) / 8 * 8
        guard size % 4096 == 0, start > end.last else { throw no("the new size has to be at least \((length * 512 + 2_000_000_000) / 1_000_000_000) GB more") }
        guard ftruncate(fd, size) == 0 else { throw no(String(cString: strerror(errno))) }
        let step = 4 << 20
        var done: Int64 = 0
        while done < length * 512 {
            let d = try read(end.first * 512 + done, Int(min(Int64(step), length * 512 - done)))
            // Holes stay holes.
            if d.contains(where: { $0 != 0 }) { try write(d, start * 512 + done) }
            done += Int64(d.count)
        }
        guard fsync(fd) == 0 else { throw no("writing failed") }

        entries.put(end.at + 32, UInt64(start)); entries.put(end.at + 40, UInt64(start + length - 1)); entries.put(main.at + 40, UInt64(start - 1))
        func made(_ me: Int64, _ other: Int64, _ table: Int64) -> Data {
            var h = header
            h.put(24, UInt64(me)); h.put(32, UInt64(other)); h.put(48, UInt64(last)); h.put(72, UInt64(table)); h.put(88, checksum(entries))
            h.put(16, UInt32(0)); h.put(16, checksum(h.prefix(headerSize)))
            return h
        }
        try write(entries, (blocks - 1 - room) * 512); try write(made(blocks - 1, 1, blocks - 1 - room), (blocks - 1) * 512)
        try write(entries, table * 512); try write(made(1, blocks - 1, table), 512)
        // The old table of the whole disk, for programs that know no other.
        var old = try read(0, 512)
        if old[450] == 0xEE { old.put(458, UInt32(clamping: blocks - 1)); try write(old, 0) }
        guard fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 else { throw no("writing failed") }
        // The place where recovery was belongs to the main partition now, which takes it as empty.
        var hole = fpunchhole_t(); hole.fp_offset = off_t((end.first * 512 + 4095) / 4096 * 4096); hole.fp_length = off_t((end.last + 1) * 512 / 4096 * 4096) - hole.fp_offset
        _ = fcntl(fd, F_PUNCHHOLE, &hole)
    }

    static func checksum(_ d: some Sequence<UInt8>) -> UInt32 {
        var c: UInt32 = 0xffff_ffff
        for b in d { c ^= UInt32(b); for _ in 0..<8 { c = c >> 1 ^ (c & 1 == 1 ? 0xedb8_8320 : 0) } }
        return ~c
    }
}

extension Data {
    func number<T: FixedWidthInteger>(_ at: Int, _: T.Type) -> T { withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: T.self)) } }
    mutating func put<T: FixedWidthInteger>(_ at: Int, _ n: T) { Swift.withUnsafeBytes(of: n.littleEndian) { replaceSubrange(at..<at + $0.count, with: $0) } }
    /// The first three parts are written with their bytes turned round.
    func uuid(_ at: Int) -> UUID {
        let b = [UInt8](self[at..<at + 16]), o = [3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15].map { b[$0] }
        return UUID(uuid: (o[0], o[1], o[2], o[3], o[4], o[5], o[6], o[7], o[8], o[9], o[10], o[11], o[12], o[13], o[14], o[15]))
    }
}

extension VMBundle {
    /// The disk as it was before it grew, until macOS in the VM has taken the new space.
    public var oldDisk: URL { url.appending(path: "disk.old.img") }
    private var newDisk: URL { url.appending(path: "disk.new.img") }
    public var diskSize: Int64 { (try? FileManager.default.attributesOfItem(atPath: disk.path))?[.size] as? Int64 ?? 0 }
    /// What of it lies on this Mac.
    public var diskTaken: Int64 { Int64(Home.room(disk)) }

    /// Makes a new disk out of a copy and puts it in place. The caller holds the lock.
    mutating func growDisk(to size: Int64) throws {
        let files = FileManager.default
        try? files.removeItem(at: newDisk)
        guard clonefile(disk.path, newDisk.path, 0) == 0 else { throw ViyError(.cloneUnsupported, "The disk can't be copied: \(String(cString: strerror(errno))).", hint: "The VM has to be on an APFS disk.") }
        do { try DiskTable.grow(newDisk, to: size) } catch { try? files.removeItem(at: newDisk); throw error }
        // Told first: if this program ends in between, `settleDisk` sees how far it came.
        meta.growth = DiskGrowth(from: diskSize, to: size)
        try save()
        guard renamex_np(newDisk.path, disk.path, UInt32(RENAME_SWAP)) == 0 else {
            meta.growth = nil; try save(); try? files.removeItem(at: newDisk)
            throw ViyError(.internalError, "The new disk can't be put in place: \(String(cString: strerror(errno))).")
        }
        try files.moveItem(at: newDisk, to: oldDisk)
    }

    /// Finishes or takes back a growth that was interrupted. The caller holds the lock.
    public mutating func settleDisk() throws {
        let files = FileManager.default
        guard files.fileExists(atPath: newDisk.path) else { return }
        // After the exchange the big disk is in place, and the old one still has the name of the new one.
        if let g = meta.growth, diskSize == g.to { try files.moveItem(at: newDisk, to: oldDisk); return }
        try files.removeItem(at: newDisk)
        if meta.growth != nil { meta.growth = nil; try save() }
    }

    /// The guest uses the new space, or it never will.
    public mutating func endGrowth(kept: Bool) throws {
        let files = FileManager.default
        if kept { try? files.removeItem(at: oldDisk) } else if files.fileExists(atPath: oldDisk.path) {
            guard rename(oldDisk.path, disk.path) == 0 else { throw ViyError(.internalError, "The old disk can't be put back: \(String(cString: strerror(errno))).") }
        }
        meta.growth = nil
        try save()
    }
}

extension Home {
    /// Makes the disk of a stopped VM bigger; it can never get smaller. macOS there takes the space at the next start, and until then the old disk is kept.
    /// `reserve` bytes have to be free on the disk of this Mac.
    public func growDisk(_ name: String, toGB gb: Int, discardState: Bool = false, reserve: Int = 8_000_000_000) throws {
        let url = try open(.vms, name).url, lock = try VMLock(url, .exclusive)
        defer { lock.release() }
        var vm = try VMBundle(url: url)
        try vm.settleDisk()
        let now = vm.diskSize, size = Int64(gb) * 1_000_000_000 / 4096 * 4096
        guard vm.meta.growth == nil else { throw ViyError(.badRequest, "The disk of \"\(name)\" grew already, and macOS there has not taken the space yet.", hint: "Start the VM first, or take it back: viy set \(name) --old-disk") }
        guard size > now, gb <= NewVM.disks.upperBound else { throw ViyError(.badRequest, "The disk has \(now / 1_000_000_000) GB. It can get bigger, up to \(NewVM.disks.upperBound) GB, but not smaller.") }
        guard vm.meta.toolsCan?.contains(Capability.growDisk.rawValue) == true else {
            throw ViyError(.toolsOutdated, "The guest tools of \"\(name)\" can't take new space on the disk.", hint: "Start the VM, run: viy tools update \(name) and shut it down")
        }
        try Self.checkFree(reserve, url)
        try Self.forgetState(&vm, discardState)
        try vm.growDisk(to: size)
    }

    /// Puts back the disk from before the growth. What was written since then is lost.
    public func takeBackDisk(_ name: String) throws {
        let url = try open(.vms, name).url, lock = try VMLock(url, .exclusive)
        defer { lock.release() }
        var vm = try VMBundle(url: url)
        try vm.settleDisk()
        guard vm.meta.growth != nil, FileManager.default.fileExists(atPath: vm.oldDisk.path) else { throw ViyError(.badRequest, "\"\(name)\" has no old disk to go back to.") }
        try vm.endGrowth(kept: false)
    }

    static func checkFree(_ need: Int, _ folder: URL) throws {
        guard let free = freeSpace(folder), free < need else { return }
        throw ViyError(.badRequest, "The disk with \(folder.path) has only \(String(format: "%.1f", Double(free) / 1e9)) GB free, and \(need / 1_000_000_000) GB are needed.")
    }
    /// Free bytes on the disk with this folder.
    public static func freeSpace(_ folder: URL) -> Int? { try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity }
}
