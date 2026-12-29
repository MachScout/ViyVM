import Foundation
import ViyProtocol

/// One account: named fields. Kept as flat JSON, for example {"login": "…", "password": "…"}.
public struct Credential: Sendable, Equatable {
    public var fields: [String: Secret]
    /// A person allowed secrets of this account in fields that are not password fields, such as a terminal.
    public var allowVisible: Bool
    /// A person allowed typing secrets of this account into a VM without guest tools, where nobody can tell which field has the focus.
    public var allowUnchecked: Bool
    /// The same as `allowVisible` for some fields alone, such as a code that sites ask for in an ordinary field.
    public var visibleFields: Set<String> = []
    /// The only applications and web sites it may go to.
    public var binding = AccountBinding()
    /// A person confirms with Touch ID or the password of this Mac each time that it is typed, whoever wants it.
    public var confirm = false

    /// The newer ones begin with a dot, which no name of a field may have: accounts of ViyVM 0.1.0 can have a field "confirm" of their own.
    static let allowVisibleKey = "allow_visible", allowUncheckedKey = "allow_unchecked", visibleFieldsKey = ".visible_fields", appsKey = ".only_apps", sitesKey = ".only_sites", confirmKey = ".confirm"
    private static let keys: Set = [allowVisibleKey, allowUncheckedKey, visibleFieldsKey, appsKey, sitesKey, confirmKey]
    /// Shown while typing anyway. Everything else is secret.
    static let visible: Set<String> = ["login", "email"]
    public static let totp = "totp"

    public init(fields: [String: Secret] = [:], allowVisible: Bool = false, allowUnchecked: Bool = false) { self.fields = fields; self.allowVisible = allowVisible; self.allowUnchecked = allowUnchecked }

    public static func isVisible(_ field: String) -> Bool { visible.contains(field) }
    /// Not to be seen on the screen. One-time codes are asked for in ordinary fields and are worthless a minute later.
    public static func isSecret(_ field: String) -> Bool { !isVisible(field) && field != totp }

    /// Whether a person allowed this field where it can be seen.
    public func maySee(_ field: String) -> Bool { allowVisible || visibleFields.contains(field) }

    /// Whether a person has to agree before this takes the place of the old one: it lets the same values go where they could not go before.
    public func isLooser(than old: Credential) -> Bool {
        allowVisible && !old.allowVisible || allowUnchecked && !old.allowUnchecked || !old.allowVisible && !visibleFields.isSubset(of: old.visibleFields) || !confirm && old.confirm || binding.isLooser(than: old.binding)
    }

    public static func check(account: String) throws {
        guard !account.isEmpty, account.count <= 100, !account.contains(where: { $0.isNewline || $0 == "/" || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }) else {
            throw ViyError(.badRequest, "Bad account name.", hint: "Up to 100 characters, without line breaks and slashes.")
        }
    }

    public static func check(field: String) throws {
        guard !keys.contains(field), field.range(of: "^[A-Za-z0-9_-]{1,40}$", options: .regularExpression) != nil else {
            throw ViyError(.badRequest, "Bad field name \"\(field.prefix(40))\".", hint: "Letters, digits, - and _, for example login, email, password, totp, pin.")
        }
    }

    /// Error messages name fields, never values.
    public init(json: JSONValue) throws {
        guard case .object(let o) = json else { throw ViyError(.badRequest, "An account has to be a JSON object.", hint: #"For example {"login": "…", "password": "…"}"#) }
        self.init()
        func yes(_ k: String) throws -> Bool {
            guard let v = o[k] else { return false }
            guard let b = v.bool else { throw ViyError(.badRequest, "\(k) must be true or false.") }
            return b
        }
        func list(_ k: String) throws -> [String] {
            guard let v = o[k] else { return [] }
            guard case .array(let a) = v, a.allSatisfy({ $0.string != nil }) else { throw ViyError(.badRequest, "\(k) must be a list of texts.") }
            return a.compactMap(\.string)
        }
        allowVisible = try yes(Self.allowVisibleKey); allowUnchecked = try yes(Self.allowUncheckedKey); confirm = try yes(Self.confirmKey)
        visibleFields = try Set(list(Self.visibleFieldsKey)); try visibleFields.forEach(Self.check(field:))
        binding = try AccountBinding(apps: list(Self.appsKey), sites: list(Self.sitesKey))
        for (k, v) in o where !Self.keys.contains(k) {
            try Self.check(field: k)
            guard let s = v.string else { throw ViyError(.badRequest, "The field \"\(k)\" must be text.") }
            if !s.isEmpty { fields[k] = Secret(s) }
        }
        if let t = fields[Self.totp] { _ = try TOTP(t) }
    }

    func json() -> JSONValue {
        var o = fields.mapValues { JSONValue.string($0.reveal()) }
        if allowVisible { o[Self.allowVisibleKey] = .bool(true) }
        if allowUnchecked { o[Self.allowUncheckedKey] = .bool(true) }
        if confirm { o[Self.confirmKey] = .bool(true) }
        for (k, l) in [(Self.visibleFieldsKey, visibleFields.sorted()), (Self.appsKey, binding.apps), (Self.sitesKey, binding.sites)] where !l.isEmpty { o[k] = .array(l.map { .string($0) }) }
        return .object(o)
    }

    /// What is typed for a field. For `totp` that is the code of this moment.
    public func text(_ field: String, account: String, at time: Date = Date()) throws -> Secret {
        guard let s = fields[field] else {
            throw ViyError(.credentialNotFound, "The account \"\(account)\" has no field \"\(field)\".", hint: "It has: \(fields.keys.sorted().joined(separator: ", "))")
        }
        return field == Self.totp ? Secret(try TOTP(s).code(at: time)) : s
    }
}

/// What may be shown of an account.
public struct CredentialSummary: Codable, Equatable, Sendable {
    public var account: String
    public var fields: [String]
    /// Its secrets may go into fields that are not password fields.
    public var allowVisible: Bool?
    /// They may be typed into a VM without guest tools.
    public var allowUnchecked: Bool?
    /// Nil instead of an empty list in all of these.
    public var visibleFields, apps, sites: [String]?
    /// A person confirms each time that it is typed.
    public var confirm: Bool?
    /// The images and VMs whose user this is; only in the list for the person.
    public var usedBy: [String]?
    public init(account: String, fields: [String], allowVisible: Bool? = nil, allowUnchecked: Bool? = nil, visibleFields: [String] = [], apps: [String] = [], sites: [String] = [], confirm: Bool = false) {
        self.account = account; self.fields = fields; self.allowVisible = allowVisible; self.allowUnchecked = allowUnchecked
        func some(_ l: [String]) -> [String]? { l.isEmpty ? nil : l }
        self.visibleFields = some(visibleFields); self.apps = some(apps); self.sites = some(sites); self.confirm = confirm ? true : nil
    }
    init(_ account: String, _ c: Credential) { self.init(account: account, fields: c.fields.keys.sorted(), allowVisible: c.allowVisible, allowUnchecked: c.allowUnchecked, visibleFields: c.visibleFields.sorted(), apps: c.binding.apps, sites: c.binding.sites, confirm: c.confirm) }

    /// The only applications and sites it goes to; none means everywhere.
    public var places: [String] { (apps ?? []) + (sites ?? []) }
    /// What a person allowed or forbade, for a list.
    public var notes: [String] {
        [allowVisible == true ? "may go into visible fields" : nil, visibleFields.map { "\($0.joined(separator: ", ")) may go into visible fields" }, allowUnchecked == true ? "may go into VMs without guest tools" : nil,
         places.isEmpty ? nil : "only for \(places.joined(separator: ", "))", confirm == true ? "you confirm each time" : nil].compactMap { $0 }
    }
}

public protocol CredentialStore: Sendable {
    func list() throws -> [CredentialSummary]
    /// Names of accounts and of their fields, without a look at any value.
    func names() throws -> [String: Set<String>]
    /// Nil when there is no such account.
    func read(_ account: String) throws -> Credential?
    func write(_ account: String, _ credential: Credential) throws
    func remove(_ account: String) throws
}

/// The accounts that can be the user of a VM.
public enum MacAccount {
    /// The first that exists counts: the one named in the VM, `macos:` with the name of the VM or of its image, `macos` for all.
    public static func names(vm: String, _ meta: VMMeta) -> [String] { [meta.macAccount, "macos:\(vm)", meta.origin.map { "macos:\($0)" }, "macos"].compactMap { $0 } }
    /// The same for an image: what its copies find, unless there is an account for the copy alone.
    public static func names(image: String, _ meta: VMMeta) -> [String] { [meta.macAccount, "macos:\(image)", "macos"].compactMap { $0 } }
    /// The name itself, and when it means the user of this VM, all others that do.
    public static func all(_ name: String, vm: String, _ meta: VMMeta) -> [String] {
        let own = names(vm: vm, meta)
        return own.contains(name) ? [name] + own.filter { $0 != name } : [name]
    }
    /// Whether it can be the user of a VM that nobody can look at now. A VM may name any account, but its login has to be a user name of macOS.
    public static func mayBeUser(_ name: String, _ c: Credential) -> Bool {
        name == "macos" || name.hasPrefix("macos:") || c.fields["login"]?.reveal().wholeMatch(of: /[a-z_][a-z0-9_-]{0,30}/) != nil
    }
    /// Saves it for all VMs of the image.
    static func command(vm: String, _ meta: VMMeta) -> String { "viy credentials set \(ShellWord.told("macos:\(meta.origin ?? vm)")) --field login --field password" }
}

extension CredentialStore {
    public func names() throws -> [String: Set<String>] { Dictionary(try list().map { ($0.account, Set($0.fields)) }) { a, _ in a } }

    public func find(_ account: String) throws -> Credential {
        guard let c = try read(account) else { throw Self.missing(account) }
        return c
    }

    static func missing(_ account: String) -> ViyError {
        ViyError(.credentialNotFound, "There is no account \"\(account)\".", hint: "See: viy credentials list. Add it with: viy credentials set \(ShellWord.told(account))")
    }

    /// `macos` means the user of the VM; see `MacAccount`.
    public func resolve(_ account: String, vm: String, meta: VMMeta) throws -> Credential {
        guard account == "macos" else { return try find(account) }
        for name in MacAccount.names(vm: vm, meta) { if let c = try read(name) { return c } }
        throw ViyError(.credentialNotFound, "The user of \"\(vm)\" is not known.", hint: "Add it with: \(MacAccount.command(vm: vm, meta))")
    }
}

public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String: Credential]
    public init(_ all: [String: Credential] = [:]) { self.all = all }
    public func list() -> [CredentialSummary] { lock.withLock { all.map { CredentialSummary($0.key, $0.value) }.sorted { $0.account < $1.account } } }
    public func read(_ account: String) -> Credential? { lock.withLock { all[account] } }
    public func write(_ account: String, _ credential: Credential) { lock.withLock { all[account] = credential } }
    public func remove(_ account: String) throws { guard lock.withLock({ all.removeValue(forKey: account) }) != nil else { throw Self.missing(account) } }
}

#if DEBUG
/// For checks on real VMs, so that they never touch the user's Keychain. Not in release builds.
struct FileCredentialStore: CredentialStore {
    let url: URL
    private func all() throws -> [String: JSONValue] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        guard case .object(let o) = try JSONDecoder().decode(JSONValue.self, from: data) else { return [:] }
        // `{"user": …, "password": …}` of the images made for checks: the user of every VM.
        if let user = o["user"], let password = o["password"], user.string != nil, password.string != nil { return ["macos": .object(["login": user, "password": password])] }
        return o
    }
    private func save(_ all: [String: JSONValue]) throws {
        if let data = try? Data(contentsOf: url), case .object(let o)? = try? JSONDecoder().decode(JSONValue.self, from: data), o["user"]?.string != nil { throw ViyError(.badRequest, "The file of the user of the test VMs is only read.") }
        guard FileManager.default.createFile(atPath: url.path, contents: try JSONEncoder().encode(JSONValue.object(all)), attributes: [.posixPermissions: 0o600]) else { throw ViyError(.internalError, "Can't write the test accounts.") }
    }
    func list() throws -> [CredentialSummary] { try all().map { try CredentialSummary($0.key, Credential(json: $0.value)) }.sorted { $0.account < $1.account } }
    func read(_ account: String) throws -> Credential? { try all()[account].map(Credential.init(json:)) }
    /// The whole file is written anew, so another process must not write between reading and saving.
    private func alone<T>(_ job: () throws -> T) throws -> T {
        let fd = open(url.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX) == 0 else { throw ViyError(.internalError, "Can't lock the file of the accounts.") }
        defer { close(fd) }
        return try job()
    }
    func write(_ account: String, _ credential: Credential) throws { try alone { var a = try all(); a[account] = credential.json(); try save(a) } }
    func remove(_ account: String) throws { try alone { var a = try all(); guard a.removeValue(forKey: account) != nil else { throw Self.missing(account) }; try save(a) } }
}
#endif

public enum Credentials {
    /// The accounts in the Keychain. What must not be typed into a VM has a service of its own.
    public static let service = "com.machscout.viyvm.credentials"
    /// The Keychain, or in debug builds the file named for a check.
    public static func store(service: String = service) -> any CredentialStore {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["VIY_TEST_CREDENTIALS"] { return FileCredentialStore(url: URL(filePath: service == Self.service ? path : "\(path).\(service)")) }
        #endif
        return KeychainCredentialStore(service: service)
    }
}
