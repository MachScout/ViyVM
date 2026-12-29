import Foundation
import Security
import Synchronization
import ViyProtocol

/// Accounts in the login Keychain, one entry each. macOS lets only programs with the signature of `viy` read them
/// without asking. Any other program would make a system window pop up, so those don't even try.
public struct KeychainCredentialStore: CredentialStore {
    private let service: String
    /// What a person allowed stands in the description too, where it can be read without the value.
    private static let plain = "ViyVM account", anyField = "any field", unchecked = "unchecked", confirm = "confirmed", fields = "visible: ", apps = "apps: ", sites = "sites: "
    static func description(_ c: Credential) -> String {
        ([plain] + [c.allowVisible ? anyField : nil, c.allowUnchecked ? unchecked : nil, c.confirm ? confirm : nil].compactMap { $0 }
            + [(fields, c.visibleFields.sorted()), (apps, c.binding.apps), (sites, c.binding.sites)].filter { !$0.1.isEmpty }.map { $0 + $1.joined(separator: " ") }).joined(separator: ", ")
    }
    static func summary(_ account: String, _ fields: [String], _ description: String?) -> CredentialSummary {
        let parts = description?.components(separatedBy: ", ")
        func list(_ start: String) -> [String] { parts?.first { $0.hasPrefix(start) }?.dropFirst(start.count).split(separator: " ").map(String.init) ?? [] }
        return CredentialSummary(account: account, fields: fields, allowVisible: parts?.contains(anyField), allowUnchecked: parts?.contains(unchecked), visibleFields: list(Self.fields), apps: list(apps), sites: list(sites), confirm: parts?.contains(confirm) == true)
    }
    private let timeout: Double
    private let signed: @Sendable () -> Bool

    public init(service: String = Credentials.service) { self.init(service: service, timeout: 5, signed: { Self.hasOwnSignature }) }
    init(service: String = Credentials.service, timeout: Double, signed: @escaping @Sendable () -> Bool) { self.service = service; self.timeout = timeout; self.signed = signed }

    /// Signed as `viy` by a developer certificate; an ad-hoc signature changes with every build.
    static let hasOwnSignature: Bool = {
        var code: SecCode?, requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(#"identifier "com.machscout.viyvm.runner" and anchor apple generic"# as CFString, [], &requirement) == errSecSuccess else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }()

    public func names() throws -> [String: Set<String>] { Dictionary(try entries()?.map { ($0.account, Set($0.fields)) } ?? []) { a, _ in a } }

    /// Names and comments only: this reads no values, so macOS asks nobody.
    private func entries() throws -> [CredentialSummary]? {
        try ask { () -> (OSStatus, [CredentialSummary]) in
            var out: CFTypeRef?
            let s = SecItemCopyMatching(query([kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]), &out)
            return (s, (out as? [[CFString: Any]] ?? []).compactMap { i in
                (i[kSecAttrAccount] as? String).map { Self.summary($0, (i[kSecAttrComment] as? String ?? "").split(separator: ",").map(String.init), i[kSecAttrDescription] as? String) }
            })
        }
    }

    public func list() throws -> [CredentialSummary] {
        // Entries of older versions don't say it outside of their value.
        return try entries()?.sorted { $0.account < $1.account }.map { var a = $0; if a.allowVisible == nil { a.allowVisible = try read(a.account)?.allowVisible }; return a } ?? []
    }

    public func read(_ account: String) throws -> Credential? {
        guard let data = try ask({ () -> (OSStatus, Data) in
            var out: CFTypeRef?
            let s = SecItemCopyMatching(query([kSecAttrAccount: account, kSecMatchLimit: kSecMatchLimitOne, kSecReturnData: true]), &out)
            return (s, out as? Data ?? Data())
        }) else { return nil }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw ViyError(.keychainUnavailable, "The Keychain entry of \"\(account)\" is not JSON.", hint: "Remove it and add the account again.") }
        return try Credential(json: json)
    }

    public func write(_ account: String, _ credential: Credential) throws {
        try Credential.check(account: account)
        let data = try JSONEncoder().encode(credential.json()), fields = credential.fields.keys.sorted().joined(separator: ",")
        _ = try ask { () -> (OSStatus, Void) in
            let new: [CFString: Any] = [kSecValueData: data, kSecAttrComment: fields, kSecAttrDescription: Self.description(credential)]
            let s = SecItemUpdate(query([kSecAttrAccount: account]), new as CFDictionary)
            guard s == errSecItemNotFound else { return (s, ()) }
            return (SecItemAdd(query(new.merging([kSecAttrAccount: account, kSecAttrLabel: "ViyVM: \(account)"]) { a, _ in a }), nil), ())
        }
    }

    public func remove(_ account: String) throws {
        guard try ask({ (SecItemDelete(query([kSecAttrAccount: account])), ()) }) != nil else { throw Self.missing(account) }
    }

    private func query(_ more: [CFString: Any]) -> CFDictionary {
        more.merging([kSecClass: kSecClassGenericPassword, kSecAttrService: service]) { a, _ in a } as CFDictionary
    }

    /// Nil when there is no such entry. A locked Keychain may wait for the user, so the answer has a time limit.
    func ask<T: Sendable>(_ job: @escaping @Sendable () -> (OSStatus, T)) throws -> T? {
        guard signed() else {
            throw ViyError(.keychainUnavailable, "This build of viy is not signed with a Developer ID, so it does not touch the Keychain.", hint: "Build it with scripts/build.sh.")
        }
        let answer = Mutex<(OSStatus, T)?>(nil), done = DispatchSemaphore(value: 0)
        let box = Box(answer: answer)
        Thread.detachNewThread { let r = job(); box.answer.withLock { $0 = r }; done.signal() }
        guard done.wait(timeout: .now() + timeout) == .success, let (status, value) = box.answer.withLock({ $0 }) else {
            throw ViyError(.keychainUnavailable, "The Keychain did not answer in \(Int(timeout.rounded(.up))) seconds.", hint: "It may be locked, or a window of macOS waits for an answer.")
        }
        switch status {
        case errSecSuccess: return value
        case errSecItemNotFound: return nil
        default: throw ViyError(.keychainUnavailable, "The Keychain refused: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")")
        }
    }

    private final class Box<T: Sendable>: Sendable {
        let answer: Mutex<(OSStatus, T)?>
        init(answer: consuming Mutex<(OSStatus, T)?>) { self.answer = answer }
    }
}
