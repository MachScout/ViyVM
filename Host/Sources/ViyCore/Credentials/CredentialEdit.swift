import Foundation
import ViyProtocol

/// Changes of one account, all or nothing. They come as JSON through standard input, never as arguments.
public struct CredentialEdit: Sendable, Equatable {
    /// The account must not exist yet, so that a new one never replaces another.
    public var new = false
    public var set: [String: Secret] = [:]
    public var remove: [String] = []
    public var rename: String?
    public var allowVisible: Bool?
    public var allowUnchecked: Bool?
    public var confirm: Bool?
    /// The whole new list; an empty one takes the rule away.
    public var visibleFields, apps, sites: [String]?
    public init() {}

    /// Error messages name fields, never values.
    public init(json data: Data) throws {
        guard case .object(let o)? = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw ViyError(.badRequest, "The change is not a JSON object.", hint: #"For example {"set": {"password": "…"}, "remove": ["pin"], "rename": "work", "allowVisible": false}"#)
        }
        for (k, v) in o {
            switch (k, v) {
            case ("new", .bool(let b)): new = b
            case ("allowVisible", .bool(let b)): allowVisible = b
            case ("allowUnchecked", .bool(let b)): allowUnchecked = b
            case ("confirm", .bool(let b)): confirm = b
            case ("visibleFields", .array(let a)) where a.allSatisfy({ $0.string != nil }): visibleFields = a.compactMap(\.string)
            case ("apps", .array(let a)) where a.allSatisfy({ $0.string != nil }): apps = a.compactMap(\.string)
            case ("sites", .array(let a)) where a.allSatisfy({ $0.string != nil }): sites = a.compactMap(\.string)
            case ("rename", .string(let s)): rename = s
            case ("remove", .array(let a)) where a.allSatisfy({ $0.string != nil }): remove = a.compactMap(\.string)
            case ("set", .object(let f)) where f.values.allSatisfy({ $0.string != nil }): set = f.compactMapValues { $0.string.map(Secret.init) }
            default: throw ViyError(.badRequest, "\"\(k)\" is not known or has a wrong kind of value.", hint: "It can have: new, set, remove, rename, allowVisible, visibleFields, allowUnchecked, apps, sites, confirm.")
            }
        }
    }

    /// Only for the pipe to `viy`.
    public func json() throws -> Data {
        var o: [String: JSONValue] = [:]
        if new { o["new"] = .bool(true) }
        if !set.isEmpty { o["set"] = .object(set.mapValues { .string($0.reveal()) }) }
        if !remove.isEmpty { o["remove"] = .array(remove.map { .string($0) }) }
        if let rename { o["rename"] = .string(rename) }
        if let allowVisible { o["allowVisible"] = .bool(allowVisible) }
        if let allowUnchecked { o["allowUnchecked"] = .bool(allowUnchecked) }
        if let confirm { o["confirm"] = .bool(confirm) }
        for (k, l) in [("visibleFields", visibleFields), ("apps", apps), ("sites", sites)] { if let l { o[k] = .array(l.map { .string($0) }) } }
        return try JSONEncoder().encode(JSONValue.object(o))
    }

    /// The fields of the account afterwards. `loosen` is called when its values could go where they could not go before, and throws when nobody agrees.
    @discardableResult public func apply(to store: any CredentialStore, _ account: String, loosen: () throws -> Void = {}) throws -> CredentialSummary {
        try Credential.check(account: account)
        let old = try store.read(account)
        if new, old != nil { throw ViyError(.badRequest, "There is already an account \"\(account)\".") }
        if old == nil, !new { throw InMemoryCredentialStore.missing(account) }
        var c = old ?? Credential()
        for f in remove { guard c.fields.removeValue(forKey: f) != nil else { throw ViyError(.credentialNotFound, "The account \"\(account)\" has no field \"\(f)\".") } }
        for (f, v) in set {
            try Credential.check(field: f)
            guard !v.isEmpty else { throw ViyError(.badRequest, "The field \"\(f)\" is empty.") }
            if f == Credential.totp { _ = try TOTP(v) }
            c.fields[f] = v
        }
        guard !c.fields.isEmpty else { throw ViyError(.badRequest, "The account would have no fields left.", hint: "Remove it with: viy credentials remove \(account)") }
        if let allowVisible { c.allowVisible = allowVisible }
        if let allowUnchecked { c.allowUnchecked = allowUnchecked }
        if let confirm { c.confirm = confirm }
        if let visibleFields { try visibleFields.forEach(Credential.check(field:)); c.visibleFields = Set(visibleFields) }
        if apps != nil || sites != nil { c.binding = try AccountBinding(apps: apps ?? c.binding.apps, sites: sites ?? c.binding.sites) }
        let name = rename ?? account
        if name != account {
            try Credential.check(account: name)
            guard try store.read(name) == nil else { throw ViyError(.badRequest, "There is already an account \"\(name)\".") }
        }
        if let old, c.isLooser(than: old) { try loosen() }
        try store.write(name, c)
        // The new one is written first: at worst both are there.
        if name != account, old != nil { try store.remove(account) }
        return CredentialSummary(name, c)
    }
}

/// The values of an account, for the person who agreed to see them.
public struct ShownCredential: Codable, Sendable {
    /// One-time codes change while they are looked at, so several of them come. The setup key itself is not shown.
    public struct Code: Codable, Sendable, Equatable { public var code: String; public var until: Date }
    public var fields: [String: String] = [:]
    public var codes: [Code] = []

    public init(_ c: Credential, only field: String? = nil, account: String, at time: Date = Date()) throws {
        if let field { _ = try c.text(field, account: account, at: time) }
        for (k, v) in c.fields where field == nil || k == field {
            guard k == Credential.totp else { fields[k] = v.reveal(); continue }
            let t = try TOTP(v)
            var at = time
            while codes.isEmpty || at < time + 90 { let end = at + t.remaining(at: at); codes.append(Code(code: t.code(at: at), until: end)); at = end + 0.001 }
        }
    }
}
