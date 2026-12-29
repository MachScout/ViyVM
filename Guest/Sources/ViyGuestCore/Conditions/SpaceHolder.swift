import Foundation
import ViyProtocol

/// Makes the free space small with files whose blocks are reserved and never written, so the disk of the VM does not grow on the Mac.
///
/// Measured on APFS of macOS 27: blocks reserved behind the end of an empty file stay after it is closed, and a disk image under it
/// grew by 2 MB for 600. With `ftruncate` to the same size APFS wrote zeros, and the image grew by all 600: so the files stay empty.
/// They live until somebody gives them back, also over a crash and a restart.
public struct SpaceHolder: Sendable {
    let folder: String
    public init(folder: String) { self.folder = folder }

    private var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { folder + "/" + $0 } }
    private var volume: statfs? {
        var s = statfs(), path = folder
        // On a new VM neither the folder is there yet nor the one around it.
        while path.count > 1, !FileManager.default.fileExists(atPath: path) { path = (path as NSString).deletingLastPathComponent }
        return statfs(path, &s) == 0 ? s : nil
    }
    /// What a program can still write. macOS may tell more, with what it could delete itself.
    public var free: Int64? { volume.map { Int64($0.f_bavail) * Int64($0.f_bsize) } }
    public var size: Int64? { volume.map { Int64($0.f_blocks) * Int64($0.f_bsize) } }
    public var held: Int64 { files.reduce(0) { var s = stat(); return stat($1, &s) == 0 ? $0 + Int64(s.st_blocks) * 512 : $0 } }

    /// macOS writes all the time, so nearly is right.
    static func tolerance(_ wanted: Int64) -> Int64 { max(5_000_000, wanted / 100) }
    public func fits(_ wanted: Int64) -> Bool { free.map { abs($0 - wanted) <= Self.tolerance(wanted) } ?? false }

    /// Leaves so much free.
    public func leave(_ wanted: Int64) throws {
        guard let now = free else { throw ViyError(.internalError, "The free space can't be read.") }
        let most = now + held
        guard most + Self.tolerance(wanted) >= wanted else {
            throw ViyError(.badRequest, "The VM has only \(ByteSize(most).text) free.", hint: "Give it a bigger disk while it is off: viy set <vm> --disk <GB>")
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // When space runs short macOS begins to delete what it can do without, and then there is more of it again.
        // And whatever writes at this moment takes some megabytes between two looks: only as much is given back as is missing. When all was
        // given back each time, the last try could end with the whole disk free, seen on 26.6.2 right after a restart.
        for _ in 0..<12 {
            guard let free, !fits(wanted) else { break }
            if free < wanted { try release(wanted - free); continue }
            try hold(free - wanted)
        }
        guard fits(wanted) else { throw ViyError(.internalError, "\(ByteSize(free ?? 0).text) stay free instead of \(ByteSize(wanted).text).") }
    }

    /// Beside the one large file there are small ones, to give back a little.
    static let spare: Int64 = 128_000_000, small: Int64 = 16_000_000

    func hold(_ bytes: Int64) throws {
        var left = bytes, part = bytes, why: Int32 = 0
        while left > 4_000_000, part > 1_000_000 {
            part = left > Self.spare ? min(part, left - Self.spare / 2) : min(part, left, Self.small)
            let path = folder + "/" + UUID().uuidString
            let fd = open(path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw ViyError(.internalError, "Can't make a file that holds space: \(String(cString: strerror(errno))).") }
            var f = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: part, fst_bytesalloc: 0)
            let ok = fcntl(fd, F_PREALLOCATE, &f) == 0
            why = errno
            Disk.settle(fd); close(fd)
            // All or nothing, so a smaller piece may still fit.
            if ok { left -= part } else { unlink(path); part /= 2 }
        }
        guard left < bytes || bytes <= 4_000_000 else { throw ViyError(.internalError, "macOS did not reserve \(ByteSize(bytes).text): \(String(cString: strerror(why))).") }
    }

    /// The smallest files first, until they make up so much.
    func release(_ bytes: Int64) throws {
        let before = free ?? 0
        var gone: Int64 = 0
        for (f, size) in files.map({ f in var s = stat(); return (f, stat(f, &s) == 0 ? Int64(s.st_blocks) * 512 : 0) }).sorted(by: { $0.1 < $1.1 }) where gone < bytes {
            guard unlink(f) == 0 else { throw ViyError(.internalError, "Can't delete \(f): \(String(cString: strerror(errno))).") }
            gone += size
        }
        // APFS frees the blocks a moment later. Others write meanwhile, so it may never look like enough: then the next look decides.
        let end = ContinuousClock.now + .seconds(2)
        while (free ?? 0) < before + gone / 2, .now < end { usleep(20_000) }
    }

    public func giveBack() throws {
        let holding = held, before = free ?? 0
        for f in files where unlink(f) != 0 { throw ViyError(.internalError, "Can't delete \(f): \(String(cString: strerror(errno))).") }
        guard holding > Self.tolerance(0) else { return }
        // APFS frees the blocks a moment later.
        let end = ContinuousClock.now + .seconds(10)
        while (free ?? 0) < before + holding / 2 {
            guard .now < end else { throw ViyError(.internalError, "The file was deleted, but macOS did not free its space.", hint: "A snapshot may hold it, see in the VM: tmutil listlocalsnapshots /") }
            usleep(50_000)
        }
    }
}
