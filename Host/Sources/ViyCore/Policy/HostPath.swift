import Foundation
import ViyProtocol

/// Where a path of this Mac really leads: links followed, and what exists told by its number on the disk instead of its name. So `..`,
/// links, upper and lower case, other spellings of a letter and the second path that macOS has for a folder all come out as the same place.
public struct HostPath: Equatable, Sendable {
    fileprivate enum Node: Equatable, Sendable {
        case there(dev_t, ino_t), new(String)
        var isThere: Bool { if case .there = self { true } else { false } }
    }
    /// From the root of the disk to the thing itself.
    private let nodes: [Node]
    /// The same place without links in it.
    public let path: String

    /// The kernel divides a path at the byte. For Swift a slash with an accent after it is another Character, and what lies behind it would go unseen.
    private static func parts(_ s: String) -> [String] { s.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) } }

    /// Throws for a path that can't be followed to its end: a link to nothing, or a folder that may not be looked into.
    public init(_ raw: String) throws {
        func bad(_ why: String) -> ViyError { ViyError(.badRequest, "It can't be said where \(raw) leads: \(why).", hint: "Give the whole path without links.") }
        guard raw.hasPrefix("/"), !raw.contains("\0") else { throw bad("it is not a whole path") }
        let parts = Self.parts(raw)
        var count = parts.count, real: String?
        // As much of it as exists; the system itself follows the links in it.
        while true {
            let some = "/" + parts.prefix(count).joined(separator: "/")
            if let p = realpath(some, nil) { real = String(cString: p); free(p); break }
            guard errno == ENOENT, count > 0 else { throw bad(String(cString: strerror(errno))) }
            var info = stat()
            // It is there, and it leads nowhere: something written to it would come out at the other end.
            if lstat(some, &info) == 0 { throw bad("\(some) is a link to something that is not there") }
            count -= 1
        }
        let rest = parts.dropFirst(count)
        guard !rest.contains(".."), !rest.contains(".") else { throw bad("it goes through a folder that is not there") }
        var nodes: [Node] = [], at = "/"
        for part in [""] + Self.parts(real!) {
            if !part.isEmpty { at += (at == "/" ? "" : "/") + part }
            var info = stat()
            guard lstat(at, &info) == 0 else { throw bad(String(cString: strerror(errno))) }
            nodes.append(.there(info.st_dev, info.st_ino))
        }
        self.nodes = nodes + rest.map { .new($0.precomposedStringWithCanonicalMapping.lowercased()) }
        path = rest.isEmpty ? real! : (real! == "/" ? "" : real!) + "/" + rest.joined(separator: "/")
    }

    public var exists: Bool { nodes.last?.isThere == true }
    public var isFolder: Bool { var info = stat(); return exists && stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR }

    /// Also true for the folder itself.
    public func isInside(_ folder: HostPath) -> Bool {
        guard case .there = folder.nodes.last else { return nodes.starts(with: folder.nodes) }
        // By its number alone: the same folder can have several ways to it.
        return nodes.contains(folder.nodes.last!)
    }
    /// It is not there yet, and something new right here could become it.
    fileprivate func canAppear(in folder: HostPath) -> Bool { !exists && nodes.count(where: \.isThere) == folder.nodes.count(where: \.isThere) }
    public func isSame(_ other: HostPath) -> Bool { isInside(other) && other.isInside(self) }
}

/// What a request does with a path of this Mac.
public struct FileUse: Codable, Equatable, Sendable {
    public var path: String
    public var writes: Bool
    /// What is there may be replaced.
    public var replaces: Bool
    public init(_ path: String, writes: Bool, replaces: Bool = false) { self.path = path; self.writes = writes; self.replaces = replaces }

    /// Something of a name that is known only later comes into this folder.
    private func goesInto(_ p: HostPath) -> Bool { writes && (path.hasSuffix("/") || p.isFolder) }

    /// Whether all it can touch is in one of the folders.
    func isInside(_ folders: [String], _ p: HostPath) -> Bool {
        folders.contains { text in
            // A folder that has become a link, or lies behind one now, is not the one that the person meant.
            guard let folder = try? HostPath(text), folder.exists, folder.path == text, p.isInside(folder) else { return false }
            // An allowed folder is not replaced itself: a link in its place would lead anywhere.
            return !writes || !p.isSame(folder) || goesInto(p) && (path.hasSuffix("/") || !replaces)
        }
    }

    /// Whether it can change one of these places, or something that holds one of them.
    func canChange(_ places: [HostPath], _ p: HostPath) -> Bool { writes && places.contains { p.isInside($0) || $0.isInside(p) && (replaces || $0.canAppear(in: p)) } }
}
