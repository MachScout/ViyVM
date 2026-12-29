import Foundation
import ViyProtocol

/// The state of the system at one moment.
struct SystemSnapshot: Sendable {
    /// Changes when a mark of older guest tools can't be compared any more: another form, other places, other things left out.
    static let form = 1

    /// Everything except the files.
    struct Rest: Codable, Equatable, Sendable {
        var form = SystemSnapshot.form
        var tools = guestToolsVersion
        var name: String
        var date: Date
        var seconds = 0.0, files = 0
        /// Version and build of macOS.
        var system: String
        /// Another one after each start of the VM.
        var start: String
        /// Another one in a copy with an identity of its own.
        var machine: String
        /// Homes whose files are in it, and who was at the screen.
        var homes: [String] = []
        var user: String?
        /// An area that could not be read is only in `unknown`.
        var areas: [String: [SystemItem]] = [:]
        var unknown: [String: String] = [:]

        var info: SystemMarkInfo { SystemMarkInfo(name: name, date: date, files: files, seconds: (seconds * 10).rounded() / 10) }
    }
    var rest: Rest
    var files: FileTable

    /// Reads everything at the same time: most of it waits for other programs.
    static func take(_ name: String, _ source: SystemSource, homes: [String], places: [SystemPlace] = SystemPlaces.all, readers: [SystemReader] = SystemReader.all, limit: Double = SystemMarkRequest.limit) -> SystemSnapshot {
        let began = ContinuousClock.now, os = ProcessInfo.processInfo.systemVersion
        var rest = Rest(name: name, date: Date(), system: "\(os.version) (\(os.build))", start: sysctl("kern.bootsessionuuid"), machine: machine(), homes: homes, user: source.session?.user)
        let found = Found(), group = DispatchGroup(), queue = DispatchQueue(label: "com.machscout.viyvm.system", attributes: .concurrent)
        for r in readers { queue.async(group: group) { found.add(r.area, Result { try r.read(source) }) } }
        // Twenty seconds of the limit are for packing it.
        let files = FileWalk(places, homes: homes, limit: max(5, limit - 20)).read()
        group.wait()
        rest.areas = found.areas; rest.unknown = found.unknown; rest.files = files.count
        rest.seconds = began.duration(to: .now) / .seconds(1)
        return SystemSnapshot(rest: rest, files: files)
    }

    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var areas: [String: [SystemItem]] = [:], unknown: [String: String] = [:]
        func add(_ area: SystemArea, _ r: Result<[SystemItem], any Error>) {
            lock.lock(); defer { lock.unlock() }
            switch r {
            case .success(let items): areas[area.rawValue] = items
            case .failure(let e): unknown[area.rawValue] = (e as? Unreadable)?.why ?? (e as? ViyError)?.message ?? "\(e)"
            }
        }
    }

    /// People have their homes in /Users. Without the user at the screen nothing is known of the others either.
    static func homes(in folder: String = "/Users") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted().filter { $0 != "Shared" && $0 != "Guest" && !$0.hasPrefix(".") }.map { folder + "/" + $0 }.filter { path in
            var s = stat()
            return lstat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR && s.st_uid >= 500
        }
    }

    // MARK: Changes

    func changes(to new: SystemSnapshot) throws -> SystemChanges {
        guard rest.form == new.rest.form else { throw ViyError(.markNotFound, "The mark \"\(rest.name)\" was made by other guest tools (\(rest.tools)) and can't be compared.", hint: "Make a new one: viy system mark <vm>") }
        var out = try files.changes(to: new.files), unknown = files.unknown(with: new.files)
        for area in Set(rest.areas.keys).union(new.rest.areas.keys).union(rest.unknown.keys).union(new.rest.unknown.keys).sorted() {
            let a = SystemArea(rawValue: area)
            guard let old = rest.areas[area], let now = new.rest.areas[area] else {
                let before = rest.unknown[area], after = new.rest.unknown[area]
                unknown.append(SystemUnknown(a, after ?? before.map { "at the time of the mark: \($0)" } ?? "the mark does not have them"))
                continue
            }
            if a == .agents, rest.user != new.rest.user { unknown.append(SystemUnknown(a, "\(rest.user ?? "nobody") was at the screen at the time of the mark, now it is \(new.rest.user ?? "nobody")")); continue }
            out += Self.changes(a, old, now)
        }
        var remarks: [String] = []
        if rest.system != new.rest.system { remarks.append("macOS was updated from \(rest.system) to \(new.rest.system), so its own changes are among these") }
        if rest.machine != new.rest.machine { remarks.append("the mark was made in the VM that this one is a copy of") } else if rest.start != new.rest.start { remarks.append("the VM was started again since the mark") }
        return SystemChanges(mark: rest.info, changes: SystemChange.sorted(out), unknown: unknown, remarks: remarks)
    }

    static func changes(_ area: SystemArea, _ old: [SystemItem], _ new: [SystemItem]) -> [SystemChange] {
        let a = Dictionary(old.map { ($0.id, $0.facts) }) { x, _ in x }, b = Dictionary(new.map { ($0.id, $0.facts) }) { x, _ in x }
        return Set(a.keys).union(b.keys).compactMap { id in
            switch (a[id], b[id]) {
            case (let f?, nil): return SystemChange(.removed, area, id, facts: f)
            case (nil, let f?): return SystemChange(.added, area, id, facts: f)
            case (let x?, let y?) where x != y:
                return SystemChange(.changed, area, id, facts: y.filter { x[$0.key] != $0.value }, before: x.filter { y[$0.key] != $0.value })
            default: return nil
            }
        }
    }

    // MARK: The machine

    private static func sysctl(_ name: String) -> String {
        var b = [UInt8](repeating: 0, count: 128), n = b.count
        return sysctlbyname(name, &b, &n, nil, 0) == 0 ? String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) : ""
    }
    private static func machine() -> String {
        var id = uuid_t(uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), wait = timespec(tv_sec: 2, tv_nsec: 0)
        return withUnsafeMutableBytes(of: &id) { gethostuuid($0.baseAddress!.assumingMemoryBound(to: UInt8.self), &wait) } == 0 ? UUID(uuid: id).uuidString : ""
    }

    // MARK: As a file

    private struct Stored: Codable { var folders: [String: Data]; var unread: [String: String]; var places: [String] }

    /// Two compressed parts, the short one first: a list of marks needs only that.
    func packed() throws -> Data {
        let e = PropertyListEncoder(); e.outputFormat = .binary
        func part(_ v: some Encodable) throws -> Data { try (try e.encode(v) as NSData).compressed(using: .lz4) as Data }
        let a = try part(rest), b = try part(Stored(folders: files.folders, unread: files.unread, places: files.places.sorted()))
        return withUnsafeBytes(of: UInt64(a.count).littleEndian) { Data($0) } + a + b
    }

    static func rest(of data: Data) throws -> Rest { try part(data, 0) }
    init(packed data: Data) throws {
        rest = try Self.rest(of: data)
        // Before the files are read: another form may have them otherwise.
        guard rest.form == Self.form else { files = FileTable(); return }
        let s: Stored = try Self.part(data, 1)
        files = FileTable(folders: s.folders, places: Set(s.places), unread: s.unread, count: rest.files)
    }
    init(rest: Rest, files: FileTable) { self.rest = rest; self.files = files }

    private static func part<T: Decodable>(_ d: Data, _ n: Int) throws -> T {
        do {
            guard d.count > 8 else { throw CocoaError(.fileReadCorruptFile) }
            let first = Int(clamping: d.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) })
            guard first >= 0, first <= d.count - 8 else { throw CocoaError(.fileReadCorruptFile) }
            let bytes = n == 0 ? d.subdata(in: 8..<(8 + first)) : d.subdata(in: (8 + first)..<d.count)
            return try PropertyListDecoder().decode(T.self, from: (bytes as NSData).decompressed(using: .lz4) as Data)
        } catch { throw ViyError(.markNotFound, "The mark is damaged.", hint: "Make a new one: viy system mark <vm>") }
    }
}
