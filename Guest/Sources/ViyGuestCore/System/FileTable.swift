import CryptoKit
import Foundation
import ViyProtocol

/// What a mark knows of one file or folder.
struct FileFact: Equatable, Sendable {
    var name: String
    var mode: UInt16
    var uid: UInt32 = 0, gid: UInt32 = 0
    /// Only those that keep a file from being changed or seen.
    var flags: UInt32 = 0
    var size: Int64 = 0
    /// Nanoseconds since 1970.
    var changed: Int64 = 0
    /// First bytes of SHA-256; 0 when it was not read.
    var hash: UInt64 = 0
    /// Where a link leads.
    var target = ""
    /// Only its type is known: see `SystemPlace.Look.names`.
    var nameOnly = false

    static let flagMask = UInt32(UF_IMMUTABLE | UF_APPEND | UF_HIDDEN | SF_IMMUTABLE | SF_APPEND)
    var type: String {
        switch mode & S_IFMT { case S_IFREG: "file"; case S_IFDIR: "folder"; case S_IFLNK: "link"; case S_IFSOCK: "socket"; case S_IFIFO: "pipe"; default: "device" }
    }
    var isFolder: Bool { mode & S_IFMT == S_IFDIR }

    /// Words for a change. The names of the owner are looked up on the way.
    var facts: [String: String] {
        var out = ["type": type]
        guard !nameOnly else { return out }
        out["mode"] = String(mode & 0o7777, radix: 8)
        out["owner"] = "\(Self.name(getpwuid(uid)?.pointee.pw_name) ?? "\(uid)"):\(Self.name(getgrgid(gid)?.pointee.gr_name) ?? "\(gid)")"
        if !target.isEmpty { out["to"] = target }
        if mode & S_IFMT == S_IFREG { out["size"] = "\(size)" }
        if flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0 { out["locked"] = "yes" }
        if flags & UInt32(UF_HIDDEN) != 0 { out["hidden"] = "yes" }
        return out
    }
    private static func name(_ p: UnsafeMutablePointer<CChar>?) -> String? { p.map { String(cString: $0) } }

    /// Nil when it is the same; otherwise what is different, before and after.
    func difference(to new: FileFact) -> (before: [String: String], after: [String: String])? {
        // What is known of only one of them can't be compared.
        if nameOnly || new.nameOnly { return type == new.type ? nil : (["type": type], ["type": new.type]) }
        var a = facts, b = new.facts
        for (k, v) in a where b[k] == v { a[k] = nil; b[k] = nil }
        // A folder has the time of the last file that came or went, which is told by itself.
        if mode & S_IFMT == S_IFREG, new.mode & S_IFMT == S_IFREG, size == new.size {
            if hash != 0, new.hash != 0 { if hash != new.hash { a["contents"] = "old"; b["contents"] = "new" } }
            else if changed != new.changed { a["written"] = Self.time(changed); b["written"] = Self.time(new.changed) }
        }
        return a.isEmpty && b.isEmpty ? nil : (a, b)
    }
    static func time(_ ns: Int64) -> String { Date(timeIntervalSince1970: Double(ns / 1_000_000_000)).formatted(.iso8601) }
}

/// All folders of a mark with what is in them. A folder is one piece of bytes: most are the same in two marks, and equal bytes need no reading.
struct FileTable: Equatable, Sendable {
    /// By path. Places that are in no other place are in the folder "", with their whole paths as names.
    var folders: [String: Data] = [:]
    /// Folders that macOS makes when they are needed and nobody takes away, such as /Library/PrivilegedHelperTools. Only what is in them counts,
    /// and whether their mode or owner changes.
    var places: Set<String> = []
    /// Folders that nobody let us read, with the reason.
    var unread: [String: String] = [:]
    var count = 0

    static func pack(_ files: [FileFact]) -> Data {
        var d = Data(capacity: files.count * 64)
        func put(_ v: some FixedWidthInteger) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func put(_ s: String) { let u = s.utf8; put(UInt16(clamping: u.count)); d.append(contentsOf: u.prefix(Int(UInt16.max))) }
        for f in files.sorted(by: { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }) {
            put(f.nameOnly ? UInt8(1) : 0); put(f.mode); put(f.uid); put(f.gid); put(f.flags); put(f.size); put(f.changed); put(f.hash); put(f.name); put(f.target)
        }
        return d
    }

    static func unpack(_ d: Data) throws -> [FileFact] {
        try d.withUnsafeBytes { raw in
            var at = 0, out: [FileFact] = []
            func take<T: FixedWidthInteger>(_: T.Type) throws -> T {
                guard at + MemoryLayout<T>.size <= raw.count else { throw ViyError(.markNotFound, "The mark is damaged.") }
                defer { at += MemoryLayout<T>.size }
                return T(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: T.self))
            }
            func text() throws -> String {
                let n = Int(try take(UInt16.self))
                guard at + n <= raw.count else { throw ViyError(.markNotFound, "The mark is damaged.") }
                defer { at += n }
                return String(decoding: raw[at..<(at + n)], as: UTF8.self)
            }
            while at < raw.count {
                let only = try take(UInt8.self) == 1
                var f = FileFact(name: "", mode: try take(UInt16.self))
                f.nameOnly = only; f.uid = try take(UInt32.self); f.gid = try take(UInt32.self); f.flags = try take(UInt32.self)
                f.size = try take(Int64.self); f.changed = try take(Int64.self); f.hash = try take(UInt64.self); f.name = try text(); f.target = try text()
                out.append(f)
            }
            return out
        }
    }

    /// Every file and folder by itself.
    func changes(to new: FileTable) throws -> [SystemChange] {
        let closed = Set(unread.keys).union(new.unread.keys)
        /// Something above it could not be read at one of the times: then what is in it says nothing.
        func isClosed(_ folder: String) -> Bool {
            guard !closed.isEmpty else { return false }
            var p = folder
            while p.count > 1 { if closed.contains(p) { return true }; p = (p as NSString).deletingLastPathComponent }
            return false
        }
        var out: [SystemChange] = []
        for folder in Set(folders.keys).union(new.folders.keys) where folders[folder] != new.folders[folder] && !isClosed(folder) {
            let a = try folders[folder].map(Self.unpack) ?? [], b = try new.folders[folder].map(Self.unpack) ?? []
            let old = Dictionary(a.map { ($0.name, $0) }) { x, _ in x }, now = Dictionary(b.map { ($0.name, $0) }) { x, _ in x }
            func path(_ name: String) -> String { folder.isEmpty ? name : folder == "/" ? "/" + name : folder + "/" + name }
            let own = Self.byXProtect(old, now)
            for f in a where now[f.name] == nil { out.append(SystemChange(.removed, .files, path(f.name), facts: f.facts)) }
            for f in b where !own.contains(f.name) {
                guard let was = old[f.name] else { out.append(SystemChange(.added, .files, path(f.name), facts: f.facts)); continue }
                if let d = was.difference(to: f) { out.append(SystemChange(.changed, .files, path(f.name), facts: d.after, before: d.before)) }
            }
        }
        let standing = places.union(new.places)
        return out.filter { $0.kind == .changed || !standing.contains($0.id) }
    }

    /// XProtect puts a newer list of certificates into /private/etc/ssl and keeps the old one beside it as cert.pem.xprotect-backup: seen on 13.6 in the
    /// first minutes of a new VM. Only a copy of what was there counts, so a certificate that an installer adds is still told.
    private static func byXProtect(_ old: [String: FileFact], _ now: [String: FileFact]) -> Set<String> {
        let ending = ".xprotect-backup"
        return Set(now.values.filter { f in
            guard f.name.hasSuffix(ending), old[f.name] != f, let was = old[String(f.name.dropLast(ending.count))] else { return false }
            return was.hash != 0 && was.hash == f.hash
        }.flatMap { [$0.name, String($0.name.dropLast(ending.count))] })
    }

    /// Folders that could not be read at one of the two times.
    func unknown(with new: FileTable) -> [SystemUnknown] {
        unread.merging(new.unread) { _, b in b }.sorted { $0.key < $1.key }.map { SystemUnknown(.files, "\($0.key): \($0.value)") }
    }
}
