import Foundation
import ViyProtocol

/// What a rule says about a thing.
public enum Decision: String, Codable, Sendable, CaseIterable, Comparable {
    case allow, ask, deny
    public static func < (a: Decision, b: Decision) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

/// The things an agent can do that have a rule. Looking has none: it is always allowed.
public enum PolicyKind: String, Codable, Sendable, CaseIterable {
    /// Mouse, keyboard and elements in the VM.
    case input
    /// Commands as the user of the VM.
    case commands
    case root
    /// Files of this Mac: into the VM, out of it, films and pictures.
    case files
    /// Building a project of this Mac, which runs what the project says on this Mac.
    case builds
    /// Typing the values of accounts.
    case accounts
    case network
    /// Giving applications in the VM permissions of macOS.
    case permissions
    /// Updates, settings and guest tools of the VM, and everything that nobody sorted.
    case system
    /// Starting, stopping, saving.
    case power
    /// Deleting the VM or its saved state.
    case delete
    /// Making new VMs. It is not about one VM, so only the rules for new VMs have it.
    case make
}

/// Something that a person allowed for good or for a while: a kind, and for accounts and files which one.
public struct Grant: Codable, Hashable, Sendable {
    public var kind: PolicyKind
    /// The name of an account, then where it may go; for files `read` or `write` and the whole path; for builds the path of the project.
    public var what: String?
    public init(_ kind: PolicyKind, _ what: String? = nil) { self.kind = kind; self.what = what }
    /// No name of an account has a slash in it. An answer without a place, as ViyVM 0.1.0 kept it, opens no place.
    public init(account: String, at place: String) { self.init(.accounts, "\(account) / \(place)") }
    /// The account alone.
    public var account: String? { kind == .accounts ? what.map { String($0.prefix { $0 != "/" }).trimmingCharacters(in: .whitespaces) } : nil }
}
extension Grant: Comparable { public static func < (a: Grant, b: Grant) -> Bool { (a.kind.rawValue, a.what ?? "") < (b.kind.rawValue, b.what ?? "") } }

/// What agents may do in a VM. What is not said is allowed, as it always was, except builds: see `unsaid`.
public struct Policy: Equatable, Sendable {
    /// Never holds `allow` where that is the same as nothing. `ask` for builds is held: the person has said it, and answers from before are over. For files and accounts it is about those that are not named below.
    public private(set) var rules: [PolicyKind: Decision] = [:]
    /// Folders of this Mac whose files agents may read and write. Whole paths without links in them.
    public var folders: [String] = []
    /// Accounts with a rule of their own.
    public var accounts: [String: Decision] = [:]
    /// Answers "always" of a person. They are about this VM alone: a copy does not get them.
    public var always: Set<Grant> = []
    /// Answers "until the machine stops". They are written down too, so that the person sees them and can take them back.
    public var untilStop: Set<Grant> = []
    /// When the person last set a rule or took answers back, in seconds since 1970. Who keeps answers elsewhere forgets them when it is another.
    public internal(set) var changed: Double?
    public init() {}

    public var isEmpty: Bool { always.isEmpty && untilStop.isEmpty && rulesAlone == Policy() }
    /// Without the answers of the person, and without when.
    var rulesAlone: Policy { var p = self; p.always = []; p.untilStop = []; p.changed = nil; return p }

    public subscript(_ kind: PolicyKind) -> Decision {
        get { kind == .files && rules[.files] == nil && !folders.isEmpty ? .deny : rules[kind] ?? Self.unsaid(kind) }
        set { rules[kind] = newValue == .allow && Self.unsaid(kind) == .allow ? nil : newValue }
    }
    /// What holds without a rule. A build runs programs on this Mac and not in the VM: who has set no rules has not allowed that,
    /// and rules from before there was this one could not say so.
    public static func unsaid(_ kind: PolicyKind) -> Decision { kind == .builds ? .ask : .allow }

    /// A rule in place of all that was said about this kind before: who sets one expects that it holds from now on, also against their own answers.
    public mutating func set(_ kind: PolicyKind, _ d: Decision) {
        self[kind] = d
        forget { $0.kind == kind || kind == .commands && $0.kind == .root }
    }
    public mutating func forget(_ which: (Grant) -> Bool = { _ in true }) {
        always = always.filter { !which($0) }; untilStop = untilStop.filter { !which($0) }
        changed = Date().timeIntervalSince1970
    }

    /// What really holds. Who may not run commands as the user can't run them as root either.
    public func decision(_ kind: PolicyKind) -> Decision { kind == .root ? max(self[.root], self[.commands]) : self[kind] }

    /// `names` are all names of one account: the user of the VM has several. The strictest rule for any of them holds.
    public func decision(account names: [String]) -> Decision { names.compactMap { accounts[$0] }.max() ?? self[.accounts] }

    // MARK: Presets

    public enum Preset: String, CaseIterable, Sendable { case open, careful, looking }

    /// `careful` asks before what reaches this Mac, its accounts or root, and before what can't be undone. `looking` allows nothing but looking.
    public init(_ preset: Preset) {
        switch preset {
        case .open: break
        case .careful: for k in [PolicyKind.root, .files, .builds, .accounts, .permissions, .system, .delete] { self[k] = .ask }
        case .looking: for k in PolicyKind.allCases { self[k] = .deny }
        }
    }
    /// The preset that this is, if it is one. `make` is there only in the rules for new VMs, so it does not count.
    public var preset: Preset? {
        func same(_ p: Policy) -> Policy { var p = p.rulesAlone; p[.make] = .allow; p[.builds] = p[.builds]; return p }
        return Preset.allCases.first { same(Policy($0)) == same(self) }
    }

    // MARK: Two of them

    /// What both allow. Where that can't be said exactly it is stricter than both.
    public func stricter(_ other: Policy) -> Policy {
        var out = Policy()
        for k in PolicyKind.allCases where k != .builds || rules[k] != nil || other.rules[k] != nil { out[k] = max(self[k], other[k]) }
        out.folders = (folders.filter { other.reaches(folder: $0) } + other.folders.filter(reaches)).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        for name in Set(accounts.keys).union(other.accounts.keys) { out.accounts[name] = max(decision(account: [name]), other.decision(account: [name])) }
        return out
    }

    /// Whether everything in this folder is allowed. Only the names count: both are without links.
    private func reaches(folder: String) -> Bool { self[.files] == .allow || folders.contains { Self.isInside(folder, $0) } }
    private static func isInside(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b.hasSuffix("/") ? b : b + "/") }

    /// Whether the new rules allow anything that the present ones do not.
    public func isLooser(than old: Policy) -> Bool {
        if PolicyKind.allCases.contains(where: { decision($0) < old.decision($0) }) { return true }
        if folders.contains(where: { !old.reaches(folder: $0) }) { return true }
        if Set(accounts.keys).union(old.accounts.keys).contains(where: { decision(account: [$0]) < old.decision(account: [$0]) }) { return true }
        return !always.isSubset(of: old.always) || !untilStop.isSubset(of: old.untilStop)
    }
}

extension Policy: Codable {
    private enum Keys: String, CodingKey, CaseIterable { case rules, folders, accounts, always, untilStop, changed }

    /// Rules that are not understood must not be left out without a word, so anything unknown is an error.
    public init(from decoder: any Decoder) throws {
        struct Word: CodingKey { var stringValue: String; var intValue: Int? { nil }; init?(stringValue s: String) { stringValue = s }; init?(intValue: Int) { nil } }
        func bad(_ why: String) -> DecodingError { .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: why)) }
        if let k = try decoder.container(keyedBy: Word.self).allKeys.first(where: { Keys(rawValue: $0.stringValue) == nil }) { throw bad("\"\(k.stringValue)\" is not known") }
        let c = try decoder.container(keyedBy: Keys.self)
        for (k, d) in try c.decodeIfPresent([String: Decision].self, forKey: .rules) ?? [:] {
            guard let kind = PolicyKind(rawValue: k) else { throw bad("there is no rule \"\(k)\"") }
            self[kind] = d
        }
        folders = try c.decodeIfPresent([String].self, forKey: .folders) ?? []
        accounts = try c.decodeIfPresent([String: Decision].self, forKey: .accounts) ?? [:]
        always = try Set(c.decodeIfPresent([Grant].self, forKey: .always) ?? [])
        untilStop = try Set(c.decodeIfPresent([Grant].self, forKey: .untilStop) ?? [])
        changed = try c.decodeIfPresent(Double.self, forKey: .changed)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(Dictionary(uniqueKeysWithValues: rules.map { ($0.key.rawValue, $0.value) }), forKey: .rules)
        if !folders.isEmpty { try c.encode(folders, forKey: .folders) }
        if !accounts.isEmpty { try c.encode(accounts, forKey: .accounts) }
        if !always.isEmpty { try c.encode(always.sorted(), forKey: .always) }
        if !untilStop.isEmpty { try c.encode(untilStop.sorted(), forKey: .untilStop) }
        try c.encodeIfPresent(changed, forKey: .changed)
    }
}
