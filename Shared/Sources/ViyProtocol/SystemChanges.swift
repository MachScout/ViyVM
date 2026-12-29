import Foundation

/// A part of the system that is compared. The guest may know parts that the host does not, and the other way round.
public struct SystemArea: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Files and folders in the places where software puts itself.
    public static let files = Self(rawValue: "files")
    /// Services of launchd for the whole system.
    public static let daemons = Self(rawValue: "daemons")
    /// Services of launchd in the session of the user at the screen.
    public static let agents = Self(rawValue: "agents")
    /// What System Settings calls login items and items allowed in the background.
    public static let backgroundItems = Self(rawValue: "background_items")
    public static let systemExtensions = Self(rawValue: "system_extensions")
    public static let kernelExtensions = Self(rawValue: "kernel_extensions")
    /// Receipts of installer packages.
    public static let packages = Self(rawValue: "packages")
    public static let users = Self(rawValue: "users")
    public static let groups = Self(rawValue: "groups")
    /// In the System keychain: names and hashes.
    public static let certificates = Self(rawValue: "certificates")
    /// Certificates that an administrator made trusted.
    public static let trust = Self(rawValue: "trust")
    public static let profiles = Self(rawValue: "profiles")
    /// What was allowed or denied in Privacy & Security.
    public static let permissions = Self(rawValue: "permissions")
    /// Rights that decide who may do something as an administrator, and what the login consists of.
    public static let rights = Self(rawValue: "rights")
    /// Network services with their DNS servers and proxies.
    public static let network = Self(rawValue: "network")
    /// Content filters, VPNs and DNS proxies of applications.
    public static let networkExtensions = Self(rawValue: "network_extensions")
    /// The firewall for applications, and rules of the packet filter.
    public static let firewall = Self(rawValue: "firewall")
    /// TCP ports that somebody listens on, and UDP ports of software that is not from Apple.
    public static let ports = Self(rawValue: "ports")
    /// System Integrity Protection, Gatekeeper, FileVault.
    public static let protection = Self(rawValue: "protection")

    /// In the order in which they are told.
    public static let all: [SystemArea] = [.files, .daemons, .agents, .backgroundItems, .systemExtensions, .kernelExtensions, .networkExtensions, .packages, .permissions, .users, .groups,
                                           .certificates, .trust, .profiles, .rights, .network, .firewall, .ports, .protection]
    public var words: String {
        switch self {
        case .files: "files"
        case .daemons: "launch daemons"
        case .agents: "launch agents"
        case .backgroundItems: "background items"
        case .systemExtensions: "system extensions"
        case .kernelExtensions: "kernel extensions"
        case .networkExtensions: "network extensions"
        case .packages: "packages"
        case .permissions: "permissions"
        case .users: "users"
        case .groups: "groups"
        case .certificates: "certificates"
        case .trust: "trusted certificates"
        case .profiles: "profiles"
        case .rights: "authorization rights"
        case .network: "network settings"
        case .firewall: "firewall"
        case .ports: "listening ports"
        case .protection: "protection of macOS"
        default: rawValue.replacingOccurrences(of: "_", with: " ")
        }
    }
    fileprivate var place: Int { Self.all.firstIndex(of: self) ?? Self.all.count }
}

/// One thing that is different.
public struct SystemChange: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case added, removed, changed
        public var sign: String { switch self { case .added: "+"; case .removed: "-"; case .changed: "~" } }
    }
    /// Files that are told together, so that a list stays short.
    public struct Inside: Codable, Equatable, Sendable {
        public var added = 0, removed = 0, changed = 0
        /// Of the files that are there now, or were there.
        public var bytes: Int64 = 0
        /// The first of them, from this folder on.
        public var some: [String] = []
        public init(added: Int = 0, removed: Int = 0, changed: Int = 0, bytes: Int64 = 0, some: [String] = []) { self.added = added; self.removed = removed; self.changed = changed; self.bytes = bytes; self.some = some }
        public var count: Int { added + removed + changed }
    }
    public var kind: Kind
    public var area: SystemArea
    /// Path, label, identifier or name.
    public var id: String
    /// How it is now, or how it was when it is gone. When it changed, only what is different.
    public var facts: [String: String]
    /// How that was before.
    public var before: [String: String]?
    public var inside: Inside?

    public init(_ kind: Kind, _ area: SystemArea, _ id: String, facts: [String: String] = [:], before: [String: String]? = nil, inside: Inside? = nil) {
        self.kind = kind; self.area = area; self.id = id; self.facts = facts; self.before = before; self.inside = inside
    }
    public var isFolder: Bool { area == .files && facts["type"] == "folder" }
}

public struct SystemMarkInfo: Codable, Equatable, Sendable {
    public var name: String
    public var date: Date
    /// Files and folders that it remembers.
    public var files: Int
    /// How long it took.
    public var seconds: Double
    public init(name: String, date: Date, files: Int, seconds: Double) { self.name = name; self.date = date; self.files = files; self.seconds = seconds }
}

/// What nobody can tell, with the reason.
public struct SystemUnknown: Codable, Equatable, Sendable {
    public var area: SystemArea
    public var why: String
    public init(_ area: SystemArea, _ why: String) { self.area = area; self.why = why }
}

public struct SystemMarkRequest: Codable, Sendable {
    /// `default` without it. One of the same name is replaced.
    public var name: String?
    public init(name: String? = nil) { self.name = name }
    public static let usual = "default"
    /// A mark of a few hundred thousand files on a slow disk that nothing has read yet.
    /// Seconds a client has to wait for the answer, and the guest tools have for it.
    public static let patience = 210.0, limit = 180.0
}

public struct SystemMarkAnswer: Codable, Equatable, Sendable {
    public var mark: SystemMarkInfo
    public var unknown: [SystemUnknown]
    /// Marks that had to go: only the newest are kept.
    public var dropped: [String]
    public init(mark: SystemMarkInfo, unknown: [SystemUnknown], dropped: [String] = []) { self.mark = mark; self.unknown = unknown; self.dropped = dropped }
}

public struct SystemMarkList: Codable, Equatable, Sendable {
    public var marks: [SystemMarkInfo]
    public init(marks: [SystemMarkInfo]) { self.marks = marks }
}

public struct SystemChangesRequest: Codable, Equatable, Sendable {
    public var mark: String?
    /// Each file by itself.
    public var all: Bool?
    /// Only the files in this folder, each by itself.
    public var inside: String?
    /// The rest of an answer that was too long: its `next`.
    public var next: String?
    public init(mark: String? = nil, all: Bool? = nil, inside: String? = nil, next: String? = nil) { self.mark = mark; self.all = all; self.inside = inside; self.next = next }
}

/// What is different from a mark.
public struct SystemChanges: Codable, Equatable, Sendable {
    public var mark: SystemMarkInfo
    public var changes: [SystemChange]
    public var unknown: [SystemUnknown]
    /// What one has to know to read it right, such as a restart since the mark.
    public var remarks: [String]
    /// How many there are, each file by itself.
    public var total: Int
    /// There is more; ask with it.
    public var next: String?
    public init(mark: SystemMarkInfo, changes: [SystemChange], unknown: [SystemUnknown] = [], remarks: [String] = [], total: Int? = nil, next: String? = nil) {
        self.mark = mark; self.changes = changes; self.unknown = unknown; self.remarks = remarks; self.total = total ?? changes.count; self.next = next
    }
    public var isEmpty: Bool { changes.isEmpty }
    public subscript(area: SystemArea) -> [SystemChange] { changes.filter { $0.area == area } }
}

extension Capability {
    /// `system.mark`, `system.marks` and `system.changes`.
    public static let systemChanges = Capability(rawValue: "system.changes.v1")
}
extension ViyError.Code {
    /// There is no such mark in the VM, or it can't be compared any more.
    public static let markNotFound = Self(rawValue: "mark_not_found")
}

// MARK: Short lists of files

extension SystemChange {
    /// Endings of folders that people take for one thing.
    static let bundles: Set = ["app", "framework", "bundle", "kext", "dext", "systemextension", "networkextension", "appex", "xpc", "plugin", "prefpane", "component", "driver", "saver", "mdimporter", "qlgenerator", "pkg"]
    /// So many files of one folder are told one by one.
    static let singles = 8

    /// Files that belong together become one change: all of a folder that came or went as a whole, what changed inside an application, and
    /// many files of one folder. The rest stays as it is.
    public static func folded(_ all: [SystemChange]) -> [SystemChange] {
        var out: [SystemChange] = [], loose: [SystemChange] = [], whole: SystemChange?
        func close() { if let w = whole { out.append(w); whole = nil } }
        // Compared by bytes with the slash first, so that everything in a folder comes right after it.
        for c in all.filter({ $0.area == .files }).sorted(by: { before($0.id, $1.id) }) {
            if var w = whole, c.id.hasPrefix(w.id + "/") {
                // In a folder that came there is nothing but what came with it.
                if !c.isFolder { w.inside!.add(c, below: w.id) }
                whole = w
                continue
            }
            close()
            if c.isFolder, c.kind != .changed { whole = c; whole!.inside = Inside() } else { loose.append(c) }
        }
        close()
        // What is loose belongs to its bundle, or to its folder when there are many.
        var groups: [String: [SystemChange]] = [:]
        for c in loose { groups[bundle(of: c.id) ?? folder(of: c.id), default: []].append(c) }
        for (place, group) in groups {
            if group.count == 1 || group.count <= singles && bundle(of: place + "/x") == nil { out += group; continue }
            var one = SystemChange(.changed, .files, place, facts: ["type": "folder"], inside: Inside())
            group.forEach { one.inside!.add($0, below: place) }
            out.append(one)
        }
        return sorted(out + all.filter { $0.area != .files })
    }

    public static func sorted(_ all: [SystemChange]) -> [SystemChange] {
        all.sorted { a, b in a.area.place != b.area.place ? a.area.place < b.area.place : before(a.id, b.id) }
    }
    static func before(_ a: String, _ b: String) -> Bool { a.utf8.lazy.map { $0 == 47 ? 0 : $0 }.lexicographicallyPrecedes(b.utf8.lazy.map { $0 == 47 ? 0 : $0 }) }

    private static func folder(of path: String) -> String { (path as NSString).deletingLastPathComponent }
    /// The outermost application or other bundle that a file is in.
    private static func bundle(of path: String) -> String? {
        var at = path.startIndex
        while let slash = path[at...].dropFirst().firstIndex(of: "/") {
            if let dot = path[at..<slash].lastIndex(of: "."), bundles.contains(path[path.index(after: dot)..<slash].lowercased()) { return String(path[..<slash]) }
            at = slash
        }
        return nil
    }
}

extension SystemChange.Inside {
    mutating func add(_ c: SystemChange, below place: String) {
        switch c.kind { case .added: added += 1; case .removed: removed += 1; case .changed: changed += 1 }
        bytes += c.facts["size"].flatMap { Int64($0) } ?? 0
        if some.count < 3 { some.append(String(c.id.dropFirst(place.count + 1))) }
    }
}

// MARK: Lines for people and models

extension SystemChange {
    public var line: String {
        func told(_ f: [String: String]) -> [String] { f.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" } }
        var out = "\(kind.sign) \(id)"
        if let i = inside {
            func files(_ n: Int) -> String { n == 1 ? "1 file" : "\(n) files" }
            if kind != .changed { return out + " (" + (i.count == 0 ? "empty folder" : "folder, \(files(i.count)), \(Self.size(i.bytes))") + ")" }
            let parts = [(i.added, "added"), (i.removed, "removed"), (i.changed, "changed")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
            return out + ": \(parts.joined(separator: ", ")): " + i.some.joined(separator: ", ") + (i.count > i.some.count ? " … and \(files(i.count - i.some.count).replacingOccurrences(of: " ", with: " more ")) in it" : "")
        }
        if kind == .changed {
            let was = before ?? [:], keys = Set(facts.keys).union(was.keys).sorted()
            let parts = keys.map { k -> String in
                switch (was[k], facts[k]) {
                case (let a?, let b?): "\(k) \(a) → \(b)"
                case (let a?, nil): "\(k) \(a) → none"
                default: "\(k) none → \(facts[k] ?? "")"
                }
            }
            return parts.isEmpty ? out : out + ": " + parts.joined(separator: ", ")
        }
        var f = facts
        if area == .files {
            // Size, owner and mode of a new file are a detail; what is special about it is not.
            let size = f["type"] == "file" ? f["size"].flatMap { Int64($0) }.map(Self.size) : nil
            let special = [f["type"].flatMap { $0 == "file" || $0 == "link" ? nil : $0 }, f["to"].map { "link to \($0)" }, size].compactMap { $0 }
            return special.isEmpty ? out : out + " (\(special.joined(separator: ", ")))"
        }
        // The name is told first, without the word.
        if let n = f.removeValue(forKey: "name"), n != id { out += " \"\(n)\"" }
        return f.isEmpty ? out : out + ": " + told(f).joined(separator: ", ")
    }

    static func size(_ n: Int64) -> String {
        if n < 1000 { return "\(n) bytes" }
        var v = Double(n) / 1000, unit = "KB"
        for u in ["MB", "GB"] where v >= 999.5 { v /= 1000; unit = u }
        return String(format: v < 10 ? "%.1f " : "%.0f ", v) + unit
    }
}

extension SystemChanges {
    /// `most` limits the lines of each part.
    public func lines(most: Int = .max, now: Date = Date()) -> [String] {
        var out = ["\(changes.isEmpty ? "Nothing changed" : total == 1 ? "1 change" : "\(total) changes") since the mark \"\(mark.name)\", made \(Self.ago(mark.date, now))"]
        out += remarks.map { "Note: \($0)" }
        var areas: [SystemArea] = []
        for c in changes where areas.last != c.area { areas.append(c.area) }
        for a in areas {
            let own = self[a]
            out.append("\(a.words):")
            out += own.prefix(most).map { "  \($0.line)" }
            if own.count > most { out.append("  … and \(own.count - most) more of these") }
        }
        out += unknown.map { "Unknown: \($0.area.words): \($0.why)" }
        return out
    }

    static func ago(_ d: Date, _ now: Date) -> String {
        let s = Int(now.timeIntervalSince(d))
        // The clock of the VM may be another one.
        if s < 0 { return d.formatted(.iso8601) }
        if s < 120 { return "\(s) s ago" }
        if s < 7200 { return "\(s / 60) min ago" }
        return s < 172_800 ? "\(s / 3600) h ago" : "\(s / 86400) days ago"
    }
}

extension SystemMarkInfo {
    public var line: String { "\(name)\t\(date.formatted(.iso8601))\t\(files) files" }
}
extension SystemMarkAnswer {
    public var lines: [String] {
        [String(format: "Marked \"%@\": %d files and folders in %.1f s", mark.name, mark.files, mark.seconds)]
            + unknown.map { "Unknown: \($0.area.words): \($0.why)" } + (dropped.isEmpty ? [] : ["Older marks were removed: \(dropped.joined(separator: ", "))"])
    }
}

extension SystemChanges {
    /// A long answer comes in parts: asks until everything is there.
    public static func whole(_ r: SystemChangesRequest, _ ask: (SystemChangesRequest) throws -> SystemChanges) throws -> SystemChanges {
        var a = try ask(r)
        while let next = a.next { let more = try ask(SystemChangesRequest(next: next)); a.changes += more.changes; a.next = more.next }
        return a
    }
    public static func whole(_ r: SystemChangesRequest, _ ask: (SystemChangesRequest) async throws -> SystemChanges) async throws -> SystemChanges {
        var a = try await ask(r)
        while let next = a.next { let more = try await ask(SystemChangesRequest(next: next)); a.changes += more.changes; a.next = more.next }
        return a
    }
}
