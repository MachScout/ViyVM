import Compression
import CryptoKit
import Foundation
import Synchronization
import ViyProtocol

/// Pieces of a disk are packed with LZ4, in the frames of Apple's library, as Tart does it.
enum LZ4 {
    static func pack(_ d: Data) throws -> Data {
        let room = d.count + d.count / 128 + (1 << 16)
        var out = Data(count: room)
        let n = out.withUnsafeMutableBytes { o in d.withUnsafeBytes { compression_encode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, room, $0.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_LZ4) } }
        guard n > 0 else { throw ViyError(.internalError, "Packing a part of the disk failed.") }
        return Data(out.prefix(n))
    }

    /// Never gives more than `size` bytes, whatever the packed ones say.
    static func unpack(_ d: Data, size: Int) throws -> Data {
        var out = Data(count: size)
        let n = d.isEmpty ? 0 : out.withUnsafeMutableBytes { o in d.withUnsafeBytes { compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, size, $0.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_LZ4) } }
        guard n == size else { throw ImageManifest.bad("a part of its disk can't be unpacked") }
        return out
    }
}

/// A disk that is read or written in pieces, by several threads at once.
final class DiskFile: Sendable {
    private let fd: Int32
    let url: URL
    /// What is compared and written at once. A block that stays the same goes on being shared with the image that the disk was cloned from.
    static let block = 1 << 16

    init(_ url: URL, write: Bool = false) throws {
        self.url = url
        let fd = open(url.path, write ? O_RDWR | O_CREAT | O_CLOEXEC : O_RDONLY | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw Self.failed(url, write ? "written" : "read") }
        self.fd = fd
    }
    deinit { Foundation.close(fd) }

    static func failed(_ url: URL, _ what: String) -> ViyError { ViyError(.internalError, "\(url.path) can't be \(what): \(String(cString: strerror(errno))).") }

    var size: Int64 { var s = stat(); return fstat(fd, &s) == 0 ? Int64(s.st_size) : 0 }
    func resize(_ n: Int64) throws { guard ftruncate(fd, off_t(n)) == 0 else { throw Self.failed(url, "written") } }
    func settle() throws { guard fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 else { throw Self.failed(url, "written") } }

    /// Nothing was ever written there. False also when the volume does not tell.
    func isHole(_ at: Int64, _ n: Int) -> Bool {
        let next = lseek(fd, off_t(at), SEEK_DATA)
        return next < 0 ? errno == ENXIO : Int64(next) >= at + Int64(n)
    }

    private func read(into b: UnsafeMutableRawBufferPointer, _ at: Int64) throws {
        var have = 0
        while have < b.count {
            let n = pread(fd, b.baseAddress! + have, b.count - have, off_t(at) + off_t(have))
            guard n > 0 else { throw Self.failed(url, "read") }
            have += n
        }
    }

    func read(_ at: Int64, _ n: Int) throws -> Data {
        var d = Data(count: n)
        try d.withUnsafeMutableBytes { try read(into: $0, at) }
        return d
    }

    /// SHA-256 of what is there.
    func digest(_ at: Int64, _ n: Int) throws -> String {
        let b = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16384)
        defer { b.deallocate() }
        var hash = SHA256(), done = 0
        while done < n {
            let part = UnsafeMutableRawBufferPointer(rebasing: b[..<min(b.count, n - done)])
            try read(into: part, at + Int64(done))
            hash.update(bufferPointer: UnsafeRawBufferPointer(part)); done += part.count
        }
        return Digested.text(hash.finalize())
    }

    /// Writes only the blocks that are different, and leaves holes where nothing but zeros is.
    func write(_ d: Data, _ at: Int64) throws {
        let old = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.block, alignment: 16384), zeros = [UInt8](repeating: 0, count: Self.block)
        defer { old.deallocate() }
        try d.withUnsafeBytes { new in
            for begin in stride(from: 0, to: new.count, by: Self.block) {
                let n = min(Self.block, new.count - begin), from = new.baseAddress! + begin, place = at + Int64(begin)
                try read(into: UnsafeMutableRawBufferPointer(rebasing: old[..<n]), place)
                if memcmp(from, old.baseAddress!, n) == 0 || memcmp(from, zeros, n) == 0 && punch(place, n) { continue }
                var sent = 0
                while sent < n {
                    let w = pwrite(fd, from + sent, n - sent, off_t(place) + off_t(sent))
                    guard w > 0 else { throw Self.failed(url, "written") }
                    sent += w
                }
            }
        }
    }

    private func punch(_ at: Int64, _ n: Int) -> Bool {
        guard at % 4096 == 0, n % 4096 == 0 else { return false }
        var hole = fpunchhole_t(); hole.fp_offset = off_t(at); hole.fp_length = off_t(n)
        return fcntl(fd, F_PUNCHHOLE, &hole) == 0
    }
}

/// Does the jobs `0..<count`, up to `width` at a time. After a failure no new one begins, and the first error is thrown.
/// On threads of its own: the jobs wait for the network, and waiting on the threads of the system would hold up others.
func parallel(_ count: Int, width: Int, _ job: @escaping @Sendable (Int) throws -> Void) throws {
    final class Shared: Sendable { let next = Mutex(0), failure = Mutex<(any Error)?>(nil) }
    let shared = Shared(), group = DispatchGroup()
    for _ in 0..<min(width, count) {
        group.enter()
        let t = Thread {
            defer { group.leave() }
            while shared.failure.withLock({ $0 == nil }) {
                let i = shared.next.withLock { n in defer { n += 1 }; return n }
                guard i < count else { return }
                do { try autoreleasepool { try job(i) } } catch { shared.failure.withLock { if $0 == nil { $0 = error } } }
            }
        }
        t.qualityOfService = .userInitiated; t.start()
    }
    group.wait()
    if let e = shared.failure.withLock({ $0 }) { throw e }
}

/// Counts what is done, for all threads, and stops them when the person does not want any more.
final class PieceMeter: Sendable {
    private struct State { var done = 0, moved: Int64 = 0, pieces = 0, told = Date.distantPast }
    private let total: Int, report: CopyProgress?, state = Mutex(State())
    init(_ total: Int, _ report: CopyProgress?) { self.total = max(1, total); self.report = report }

    /// `bytes` went over the network for this piece, or nil when it was not needed.
    func add(_ bytes: Int64?) throws {
        let share: Double? = state.withLock { s in
            s.done += 1
            if let bytes { s.moved += bytes; s.pieces += 1 }
            guard Date().timeIntervalSince(s.told) > 0.2 || s.done == total else { return nil }
            s.told = Date()
            return Double(s.done) / Double(total)
        }
        if let share, report?(share) == false { throw CancellationError() }
    }
    var moved: (pieces: Int, bytes: Int64) { state.withLock { ($0.pieces, $0.moved) } }
}
