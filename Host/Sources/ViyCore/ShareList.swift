import Foundation
import ViyProtocol

/// The folders of this Mac that VMs may get as shared folders, in `shared-folders.json` beside the settings: one list for all VMs, so copies
/// need nothing of their own. Which of them a VM gets stands in its `viy.json`. That lies in the folder of the VM, and a VM of somebody else
/// comes with one that somebody else wrote, so on its own it opens nothing.
public struct ShareList: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var path: String, writable: Bool
        public init(path: String, writable: Bool) { self.path = path; self.writable = writable }
    }
    public private(set) var folders: [Entry] = []

    static func file(_ support: URL) -> URL { support.appending(path: "shared-folders.json") }

    /// Nil when there is no list. One that can't be read allows nothing.
    static func read(_ support: URL) -> ShareList? {
        do { return try JSONDecoder().decode(ShareList.self, from: Data(contentsOf: file(support))) } catch let e as CocoaError where e.code == .fileReadNoSuchFile { return nil } catch { return ShareList() }
    }

    /// Also a folder inside of one in the list.
    public func allows(_ s: SharedFolder) -> Bool {
        let wanted = Self.parts(s.path)
        return folders.contains { wanted.starts(with: Self.parts($0.path)) && ($0.writable || !s.writable) }
    }
    /// Without "..", and the same for /tmp and /private/tmp. A link on the way is refused by `Home.check(shares:of:)`.
    private static func parts(_ path: String) -> [String] { URL(fileURLWithPath: path).standardizedFileURL.pathComponents }

    /// Never takes a right away: another VM may use it.
    mutating func add(_ s: SharedFolder) {
        guard !allows(s) else { return }
        folders.removeAll { Self.parts($0.path) == Self.parts(s.path) }
        folders.append(Entry(path: s.path, writable: s.writable))
    }
    mutating func remove(_ path: String) -> Bool { let n = folders.count; folders.removeAll { Self.parts($0.path) == Self.parts(path) }; return folders.count < n }

    /// The app, a terminal and a runner may write at once.
    static func update<T>(_ support: URL, _ change: (inout ShareList) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let gate = Darwin.open(support.path, O_RDONLY | O_CLOEXEC)
        guard gate >= 0, flock(gate, LOCK_EX) == 0 else { throw ViyError(.internalError, "Can't lock \(support.path): \(String(cString: strerror(errno))).") }
        defer { close(gate) }
        let old = read(support)
        var new = old ?? ShareList()
        let result = try change(&new)
        if new != old { try VMBundle.encoder.encode(new).write(to: file(support), options: .atomic) }
        return result
    }
}

extension Home {
    /// Makes the list, once, from what the VMs share that are there now: their owner is not asked about them. So it has to be made before VMs
    /// from elsewhere can come. While the main folder is away nobody can tell what is there, so that waits, unless `now`.
    public func learnShares(support: URL = defaultURL, now: Bool = false) throws {
        guard ShareList.read(support) == nil, now || FileManager.default.fileExists(atPath: url.path) else { return }
        // Also what is set for good, when this process was given other folders.
        let places = [self, Home.current(environment: [:], support: support)].flatMap(\.places)
        let found = places.flatMap { p in Self.names(in: p).flatMap { (try? VMBundle(url: p.appending(path: $0)).meta.extras?.shares) ?? [] } }
        try ShareList.update(support) { list in
            // Another program may have made it meanwhile.
            if ShareList.read(support) == nil { found.forEach { list.add($0) } }
        }
    }

    public func shareList(support: URL = defaultURL) throws -> ShareList { try learnShares(support: support); return ShareList.read(support) ?? ShareList() }

    /// Lets VMs have these folders.
    public func allow(_ shares: [SharedFolder], support: URL = defaultURL) throws {
        try learnShares(support: support)
        try check(shares: shares, of: nil, support: support)
        try ShareList.update(support) { list in shares.forEach { list.add($0) } }
    }

    /// Takes a folder off the list. VMs that name it don't start any more; one that runs keeps it until it stops.
    public func disallow(_ path: String, support: URL = defaultURL) throws {
        try learnShares(support: support)
        guard try ShareList.update(support, { $0.remove(path) }) else { throw ViyError(.badRequest, "\(path) is not in the list.", hint: "See: viy config shares") }
    }

    /// Shared folders in the settings of the VM that are not in the list.
    public func strangeShares(_ vm: VMBundle, support: URL = defaultURL) throws -> [SharedFolder] {
        guard let shares = vm.meta.extras?.shares, !shares.isEmpty else { return [] }
        let list = try shareList(support: support)
        return shares.filter { !list.allows($0) }
    }

    /// Right before the folders are opened.
    public func checkAllowed(_ vm: VMBundle, support: URL = defaultURL) throws {
        let new = try strangeShares(vm, support: support)
        guard let first = new.first else { return }
        let list = new.map { "\(ShellWord.told($0.path))\($0.writable ? " (for writing too)" : "")" }.joined(separator: ", ")
        throw ViyError(.shareNotAllowed, "\"\(vm.name)\" would open folders that VMs may not have on this Mac: \(list).",
                       hint: "If it should have them: viy config shares add \(ShellWord.told(first.path + (first.writable ? ":rw" : ""))). If not: viy set \(vm.name) --unshare \(ShellWord.told(first.name))")
    }
}

extension ViyError.Code {
    /// The settings of a VM name a folder that is not in the list of those that VMs may have.
    public static let shareNotAllowed = Self(rawValue: "share_not_allowed")
}
