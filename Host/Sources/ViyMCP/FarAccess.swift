import Foundation
import ViyCore
import ViyProtocol

/// VMs on other Macs, named `studio/test-1`. What is not asked of a runner is done by the `viy` over there.
struct FarAccess: Sendable {
    let client: String
    /// Read anew each time: a Mac that a person adds is there at once.
    var macs: @Sendable () -> [Mac] = { Mac.all() }

    static let hint = "VMs and images on other Macs of the person are called mac/name, such as studio/test-1; use that name in every tool. Two VMs run at a time on each Mac. A copy stays on the Mac of its image, and so do accounts: vm_credentials calls those studio/account. Paths of files are always of this Mac."

    private func link(_ mac: Mac) -> SSHLink { SSHLink(mac, client: client) }

    func list() -> [VMSummary] {
        parallel(macs()) { mac -> [VMSummary] in
            do { return try link(mac).list() } catch { return [VMSummary(name: mac.name, kind: "mac", state: "unavailable", error: error as? ViyError ?? ViyError(.internalError, "\(error)"))] }
        }.flatMap { $0 }
    }

    /// Names only. A Mac that can't tell its accounts is there with the reason.
    func credentials() -> [CredentialSummary] {
        parallel(macs()) { mac -> [CredentialSummary] in
            do {
                let all: [CredentialSummary] = try link(mac).answer(["macs", "accounts", "--json"], limit: 40)
                return all.map { var c = $0; c.account = "\(mac.name)/\(c.account)"; return c }
            } catch { return [CredentialSummary(account: "\(mac.name)/ is unknown: \((error as? ViyError)?.message ?? "\(error)")", fields: [])] }
        }.flatMap { $0 }
    }

    /// The Mac of the image and of its copy is the same one.
    static func pair(_ source: (mac: Mac?, name: String), _ copy: (mac: Mac?, name: String)) throws -> Mac? {
        guard source.mac != copy.mac else { return source.mac }
        throw ViyError(.badRequest, "A copy stays on the Mac of its image.", hint: source.mac.map { "Call it \($0.name)/\(copy.name)." } ?? "Take an image of \(copy.mac!.name): see vm_list.")
    }

    func clone(_ mac: Mac, _ source: String, to name: String, _ identity: IdentityChoice, state: Bool) throws {
        let words = switch identity {
        case .automatic: [String]()
        case .keep: ["--keep-identity"]
        case .new: ["--new-identity"]
        case .ecid(let e): ["--ecid", "0x" + String(e, radix: 16)]
        }
        try link(mac).run(["clone", source, name] + words + (state ? [] : ["--no-state"]) + ["--json"], limit: 600)
    }
    func start(_ mac: Mac, _ name: String, wait: Bool, fresh: Bool, network: Bool, recovery: Bool) throws {
        try link(mac).run(["start", name] + (wait ? ["--wait"] : []) + (fresh ? ["--fresh"] : []) + (network ? ["--net"] : []) + (recovery ? ["--recovery"] : []) + ["--json"], limit: 700)
    }
    func stop(_ mac: Mac, _ name: String, force: Bool, save: Bool) throws {
        try link(mac).run(save ? ["save", name, "--json"] : ["stop", name] + (force ? ["--force"] : []) + ["--json"], limit: 700)
    }
    func delete(_ mac: Mac, _ name: String) throws { try link(mac).run(["delete", name, "--json"], limit: 300) }
    func state(_ mac: Mac, _ name: String) throws -> (state: VMState, error: ViyError?) { let l = try link(mac).look(name); return (l.state, l.error) }
    func note(_ mac: Mac, _ name: String) -> String? { try? link(mac).look(name, note: true).note }

    func call(_ mac: Mac, _ vm: String, _ method: String, _ params: JSONValue, timeout: Double, still: @escaping @Sendable () throws -> Void = {}) throws -> (result: JSONValue, data: Data?) {
        var params = params
        // An account as vm_credentials calls it. Only its name goes over there; the runner reads the value from the Keychain of its own Mac.
        if method == "vm.type_credential", case .object(var o) = params, let account = o["account"]?.string, account.hasPrefix(mac.name + "/") {
            o["account"] = .string(String(account.dropFirst(mac.name.count + 1))); params = .object(o)
        }
        let c = try VMClient(mac: mac, vm: vm, clientId: client)
        c.still = still
        return try c.call(method, params, timeout: timeout)
    }
}
