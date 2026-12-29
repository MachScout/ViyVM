import CryptoKit
import Foundation
import ViyProtocol

/// Reads the places on several threads. Links are never followed, and neither are other disks.
final class FileWalk: @unchecked Sendable {
    private struct Job { var path: String; var place: Int }
    private let places: [SystemPlace], leftOut: Set<String>, patterns: [[Pattern]], end: Date
    /// Places inside of other places: they are read by their own rules only.
    private let own: Set<String>
    private let lock = NSCondition()
    private var jobs: [Job] = [], busy = 0, table = FileTable(), late = false

    /// A name with `*` and `?`. Most of them ask only for the beginning, and every file has to pass all of them.
    enum Pattern {
        case exact(String), start(String), any(String)
        init(_ s: String) { self = !s.contains { "*?".contains($0) } ? .exact(s) : s.hasSuffix("*") && !s.dropLast().contains { "*?".contains($0) } ? .start(String(s.dropLast())) : .any(s) }
        func fits(_ name: String) -> Bool { switch self { case .exact(let e): name == e; case .start(let p): name.hasPrefix(p); case .any(let p): fnmatch(p, name, 0) == 0 } }
    }

    /// `homes` take the place of `~`.
    init(_ places: [SystemPlace] = SystemPlaces.all, homes: [String], leftOut: [LeftOut] = SystemPlaces.leftOut, limit: Double) {
        self.places = places.flatMap { p in p.path == "~" || p.path.hasPrefix("~/") ? homes.map { var q = p; q.path = $0 + p.path.dropFirst(); return q } : [p] }
        self.leftOut = Set(leftOut.map(\.path)); patterns = self.places.map { $0.without.map(Pattern.init) }; end = Date() + limit
        own = Set(self.places.map(\.path))
    }

    static let threads = 4

    func read() -> FileTable {
        var roots: [FileFact] = []
        for (i, p) in places.enumerated() {
            guard let f = Self.fact(AT_FDCWD, p.path, name: p.path, nameOnly: p.look == .names) else { continue }
            // Told by the place around it already, if there is one.
            if !places.contains(where: { Self.contains($0, p.path) }) { roots.append(f) }
            if f.isFolder { jobs.append(Job(path: p.path, place: i)) }
        }
        table.places = own
        table.folders[""] = FileTable.pack(roots); table.count = roots.count
        let group = DispatchGroup()
        for _ in 0..<Self.threads { group.enter(); Thread.detachNewThread { [self] in work(); group.leave() } }
        group.wait()
        if late { places.map(\.path).filter { p in jobs.contains { $0.path == p || $0.path.hasPrefix(p + "/") } }.forEach { table.unread[$0] = "there are too many files to read in the time that a mark may take" } }
        return table
    }

    /// Whether a place shows this path by itself.
    private static func contains(_ p: SystemPlace, _ path: String) -> Bool {
        p.path != path && (p.look == .names ? (path as NSString).deletingLastPathComponent == p.path : path.hasPrefix(p.path + "/") && FileManager.default.fileExists(atPath: p.path))
            && !p.without.map(Pattern.init).contains { $0.fits((path as NSString).lastPathComponent) }
    }

    private func work() {
        while true {
            lock.lock()
            while jobs.isEmpty, busy > 0 { lock.wait() }
            if Date() > end, !jobs.isEmpty { late = true }
            guard !late, let job = jobs.popLast() else { lock.broadcast(); lock.unlock(); return }
            busy += 1
            lock.unlock()
            let (files, more, wrong) = autoreleasepool { list(job) }
            lock.lock()
            if let wrong { table.unread[job.path] = wrong }
            // An empty folder is there too: its entry in the folder above tells that.
            if !files.isEmpty { table.folders[job.path] = FileTable.pack(files); table.count += files.count }
            jobs += more; busy -= 1
            lock.broadcast(); lock.unlock()
        }
    }

    private func list(_ job: Job) -> (files: [FileFact], more: [Job], wrong: String?) {
        guard let d = opendir(job.path) else {
            // Gone since its folder was read.
            return ([], [], errno == ENOENT || errno == ENOTDIR ? nil : String(cString: strerror(errno)))
        }
        defer { closedir(d) }
        let fd = dirfd(d), place = places[job.place]
        var here = stat(), files: [FileFact] = [], more: [Job] = []
        fstat(fd, &here)
        while let e = readdir(d) {
            let name = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
            if name == "." || name == ".." || SystemPlaces.names.contains(name) || patterns[job.place].contains(where: { $0.fits(name) }) { continue }
            let path = job.path + "/" + name
            if leftOut.contains(path) { continue }
            var s = stat()
            guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            var f = FileFact(name: name, mode: s.st_mode)
            if place.look == .names { f.nameOnly = true; f.mode &= S_IFMT } else {
                f = Self.fact(s, name)
                if f.mode & S_IFMT == S_IFLNK { f.target = Self.link(fd, name) }
                if case .whole(true) = place.look, f.mode & S_IFMT == S_IFREG, f.size <= SystemPlaces.hashed { f.hash = Self.hash(fd, name) }
                // Its contents have rules of their own when it is a place itself.
                if f.isFolder, s.st_dev == here.st_dev, !own.contains(path) { more.append(Job(path: path, place: job.place)) }
            }
            files.append(f)
        }
        return (files, more, nil)
    }

    private static func fact(_ s: stat, _ name: String) -> FileFact {
        FileFact(name: name, mode: s.st_mode, uid: s.st_uid, gid: s.st_gid, flags: s.st_flags & FileFact.flagMask, size: s.st_mode & S_IFMT == S_IFREG ? s.st_size : 0,
                 changed: s.st_mode & S_IFMT == S_IFREG ? Int64(s.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(s.st_mtimespec.tv_nsec) : 0)
    }
    private static func fact(_ fd: Int32, _ path: String, name: String, nameOnly: Bool) -> FileFact? {
        var s = stat()
        guard fstatat(fd, path, &s, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        if nameOnly { var f = FileFact(name: name, mode: s.st_mode & S_IFMT); f.nameOnly = true; return f }
        return fact(s, name)
    }
    private static func link(_ fd: Int32, _ name: String) -> String {
        var b = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let n = b.withUnsafeMutableBytes { readlinkat(fd, name, $0.baseAddress!.assumingMemoryBound(to: CChar.self), $0.count) }
        return String(decoding: b.prefix(max(0, n)), as: UTF8.self)
    }
    private static func hash(_ fd: Int32, _ name: String) -> UInt64 {
        // Without waiting: it may be a pipe by now.
        let f = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard f >= 0 else { return 0 }
        defer { close(f) }
        var h = SHA256(), b = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let n = Darwin.read(f, &b, b.count)
            if n < 0 { return 0 }
            if n == 0 { break }
            h.update(data: b[0..<n])
        }
        return h.finalize().withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
    }
}
