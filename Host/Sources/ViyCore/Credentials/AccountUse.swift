import Foundation
import ViyProtocol

/// Which images and VMs have an account as their user. They only name it, so nobody else would know before the account is gone.
public struct AccountUse: Sendable {
    /// For each account what uses it, such as `image ventura`, images first.
    public private(set) var users: [String: [String]] = [:]
    /// False when a disk with VMs is away, or something could not be read: then an account without users may still have some.
    public private(set) var whole = true

    /// `known` are the names of all accounts there are. Only the first that exists is typed, so only that one counts.
    public init(_ home: Home, known: Set<String>) {
        func add(_ what: String, _ names: [String]) { if let a = names.first(where: known.contains) { users[a, default: []].append(what) } }
        for (kind, word) in [(Home.Kind.images, "image"), (.vms, "VM")] {
            for name in home.names(kind) {
                guard let meta = try? home.open(kind, name).meta else { whole = false; continue }
                add("\(word) \(name)", kind == .images ? MacAccount.names(image: name, meta) : MacAccount.names(vm: name, meta))
            }
        }
        // An image that is still being built has its account already.
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: home.buildsFolder.path)) ?? []).sorted() where !name.hasPrefix(".") {
            guard let making = Making.read(home, name) else { whole = false; add("unfinished image \(name)", ["macos:\(name)"]); continue }
            if let account = making.account { add("unfinished \(making.machine ? "VM" : "image") \(name)", [account]) }
        }
        if !home.away().isEmpty || !FileManager.default.fileExists(atPath: home.url.path) { whole = false }
    }

    /// "a, b and 7 more".
    public static func words(_ all: [String], limit: Int = 4) -> String {
        guard all.count > limit + 1 else { return all.joined(separator: ", ") }
        return all.prefix(limit).joined(separator: ", ") + " and \(all.count - limit) more"
    }

    /// To be told after a VM or an image was deleted: that its account stays, and why. `names` are those of the account it had.
    /// Nil when that says nothing new, as for one of many copies of an image.
    public static func afterDeleting(_ name: String, names: [String], _ home: Home, _ store: any CredentialStore = Credentials.store()) -> String? {
        guard let known = (try? store.names()).map({ Set($0.keys) }), let account = names.first(where: known.contains), account.hasPrefix("macos:") else { return nil }
        let use = AccountUse(home, known: known), users = use.users[account] ?? []
        guard users.isEmpty else { return account == "macos:\(name)" ? "The account \(account) stays in the Keychain, because it is still used by: \(words(users))." : nil }
        guard use.whole else { return "The account \(account) stays in the Keychain. Some VMs or images can't be looked at now, so nobody can say whether they use it." }
        return "The account \(account) stays in the Keychain, and no image or VM here uses it any more. If you don't need it: viy credentials remove \(ShellWord.told(account))"
    }
}
