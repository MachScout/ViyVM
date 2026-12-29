import CryptoKit
import Foundation
import ViyProtocol

/// Told how much is done, from 0 to 1. False stops the copying.
public typealias CopyProgress = @Sendable (Double) -> Bool

/// Copies files in full, for example to another disk: only what is written in them, not the holes. Every copy is read back and compared.
package final class CopyMeter {
    private let total: Double, report: CopyProgress?
    private var done = 0.0, told = Date.distantPast

    package init(_ files: [URL], _ report: CopyProgress?) { total = Double(max(1, files.reduce(0) { $0 + Home.room($1) } * 2)); self.report = report }

    private func add(_ bytes: Int) throws {
        done += Double(bytes)
        guard let report, Date().timeIntervalSince(told) > 0.2 else { return }
        told = Date()
        if !report(min(1, done / total)) { throw CancellationError() }
    }

    package func copy(_ from: URL, to: URL) throws {
        func failed(_ what: String) -> ViyError { ViyError(.internalError, "\(what) \(from.lastPathComponent) failed: \(String(cString: strerror(errno))).") }
        let source = open(from.path, O_RDONLY | O_CLOEXEC)
        guard source >= 0 else { throw failed("Reading") }
        defer { close(source) }
        var info = stat()
        guard fstat(source, &info) == 0 else { throw failed("Reading") }
        let new = open(to.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, info.st_mode & 0o777)
        guard new >= 0 else { throw failed("Writing") }
        defer { close(new) }
        // Past the cache: these files are bigger than the memory, and what is compared has to come from the disk.
        _ = fcntl(source, F_NOCACHE, 1); _ = fcntl(new, F_NOCACHE, 1)
        guard ftruncate(new, info.st_size) == 0 else { throw failed("Writing") }

        let size = 4 << 20, buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16384)
        defer { buffer.deallocate() }
        var ranges: [Range<off_t>] = [], at: off_t = 0
        while at < info.st_size {
            let begin = lseek(source, at, SEEK_DATA)
            if begin < 0 {
                if errno == ENXIO { break }
                // The volume does not tell about holes.
                ranges.append(at..<info.st_size); break
            }
            let end = lseek(source, begin, SEEK_HOLE)
            ranges.append(begin..<(end > begin ? end : info.st_size)); at = ranges.last!.upperBound
        }
        func each(_ file: Int32, _ body: (UnsafeRawBufferPointer, off_t) throws -> Void) throws -> SHA256.Digest {
            var hash = SHA256()
            for r in ranges {
                var at = r.lowerBound
                while at < r.upperBound {
                    let n = pread(file, buffer.baseAddress, min(size, Int(r.upperBound - at)), at)
                    guard n > 0 else { throw failed("Reading") }
                    let part = UnsafeRawBufferPointer(rebasing: buffer[..<n])
                    hash.update(bufferPointer: part); try body(part, at); try add(n)
                    at += off_t(n)
                }
            }
            return hash.finalize()
        }
        let written = try each(source) { part, at in
            var sent = 0
            while sent < part.count {
                let n = pwrite(new, part.baseAddress! + sent, part.count - sent, at + off_t(sent))
                guard n > 0 else { throw failed("Writing") }
                sent += n
            }
        }
        guard fcntl(new, F_FULLFSYNC) == 0 || fsync(new) == 0 else { throw failed("Writing") }
        guard try each(new, { _, _ in }) == written else { throw ViyError(.internalError, "The copy of \(from.lastPathComponent) differs from the original, so it was not kept.", hint: "Check the disk with Disk Utility.") }
        // The time of a saved state is shown to people.
        var times = [info.st_atimespec, info.st_mtimespec]
        futimens(new, &times)
    }
}

extension Home {
    /// Bytes that a file takes on the disk.
    static func room(_ file: URL) -> Int { var s = stat(); return stat(file.path, &s) == 0 ? Int(s.st_blocks) * 512 : 0 }

    /// Bytes that a VM or an image takes. Part of them it may share with its instant copies.
    public static func room(of bundle: URL) -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: bundle.path)) ?? []).reduce(0) { $0 + room(bundle.appending(path: $1)) } }

    /// Instant copies and moves are possible only within one volume.
    public static func sameDisk(_ a: URL, _ b: URL) -> Bool {
        var x = stat(), y = stat()
        return stat(a.path, &x) == 0 && stat(b.path, &y) == 0 && x.st_dev == y.st_dev
    }

    static func checkRoom(_ files: [URL], _ folder: URL) throws {
        let need = files.reduce(0) { $0 + room($1) }
        guard let free = freeSpace(folder), free < need else { return }
        func gb(_ n: Int) -> String { String(format: "%.1f GB", Double(n) / 1e9) }
        throw ViyError(.badRequest, "\(gb(need)) have to be copied, but the disk with \(folder.path) has only \(gb(free)) free.")
    }

    /// Removes what interrupted copies and deletions left behind.
    static func sweep(_ folder: URL) {
        for n in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where n.hasPrefix(".partial-") || n.hasPrefix(".deleted-") {
            let left = folder.appending(path: n)
            guard UUID(uuidString: String(n.dropFirst(9))) != nil, let at = (try? FileManager.default.attributesOfItem(atPath: left.path))?[.modificationDate] as? Date,
                  Date().timeIntervalSince(at) > 60, !VMLock.isHeld(left) else { continue }
            try? FileManager.default.removeItem(at: left)
        }
    }
}
