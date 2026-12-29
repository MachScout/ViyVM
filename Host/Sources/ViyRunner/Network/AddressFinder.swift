import Foundation
import ViyCore
import ViyProtocol

/// The IPv4 address of the VM. The guest tools know it. While they don't answer, or when there are none, the list of addresses that this Mac
/// has given to its VMs is asked, and only for what came into it since the start: it also keeps addresses that a VM had days ago.
@MainActor final class AddressFinder {
    let guest: GuestHub, mac: String
    private let leases: Leases
    /// Nil when nobody could read what was there. Then no entry can be told from an old one.
    private let before: Set<Leases.Entry>?
    /// False after a saved state went on, until the router has answered: macOS there still has the address from before, which may lead nowhere.
    var confirmed = true

    /// To be made before the VM starts.
    init(guest: GuestHub, mac: String, leases: Leases = .init()) { self.guest = guest; self.mac = mac; self.leases = leases; before = leases.entries(mac).map(Set.init) }

    func find() async throws -> VMAddress {
        if let root = guest.parts[.root] {
            if !confirmed {
                guard (try? await NetworkBack(guest: guest, seconds: 2, forTools: 0).wait()) == true else { throw Self.unknown("The VM went on from a saved state, and its network is not back yet.") }
                confirmed = true
            }
            // Any guest tools can do this. As root it also works while nobody is logged in.
            let r = ExecRequest(command: ["/sbin/ifconfig"], timeout: 3, root: root.hello.capabilities.contains(.asRoot) ? true : nil)
            if let a: ExecResult = try? await root.call("exec.run", JSONValue(encoding: r), timeout: 4).decode(), a.status == 0, !a.timedOut {
                guard let ip = Self.address(in: a.output, mac: mac) else { throw Self.unknown("macOS in the VM has no address yet.") }
                return VMAddress(ip: ip, source: .guestTools)
            }
        }
        let now = UInt64(Date().timeIntervalSince1970)
        guard let before, let ip = leases.entries(mac)?.filter({ !before.contains($0) && $0.until > now }).max(by: { $0.until < $1.until })?.ip else {
            throw Self.unknown("The guest tools don't answer, and no address is known that this Mac has given the VM since its start.")
        }
        return VMAddress(ip: ip, source: .leases)
    }

    nonisolated static func unknown(_ why: String) -> ViyError { ViyError(.addressUnknown, why, hint: "Wait for it: viy ip <vm> --wait 60") }

    /// The address of the network card that ViyVM gave to the VM. One that macOS made up because nobody gave it any does not count.
    nonisolated static func address(in ifconfig: String, mac: String) -> String? {
        var mine = false
        for line in ifconfig.split(separator: "\n") {
            // The name of the next card.
            if line.first?.isWhitespace == false { mine = false; continue }
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.count > 1 else { continue }
            if words[0] == "ether" { mine = Leases.plain(String(words[1])) == Leases.plain(mac) }
            if mine, words[0] == "inet", isUsable(words[1]) { return String(words[1]) }
        }
        return nil
    }

    /// An IPv4 address that a network card can have. Not one that macOS made up itself, of the loopback, or for groups.
    nonisolated static func isUsable(_ ip: Substring) -> Bool {
        var a = in_addr()
        guard inet_pton(AF_INET, String(ip), &a) == 1 else { return false }
        let n = UInt32(bigEndian: a.s_addr)
        return (1..<224).contains(n >> 24) && n >> 24 != 127 && n >> 16 != 0xa9fe
    }
}

/// `/var/db/dhcpd_leases`, where macOS writes down which addresses it gave out.
struct Leases {
    var file = URL(filePath: "/var/db/dhcpd_leases")
    struct Entry: Hashable { var ip: String, until: UInt64 }

    /// All of this network card, also old ones. Nil when the file can't be read; one that is not there yet has none.
    func entries(_ mac: String) -> [Entry]? {
        do { return Self.entries(mac, in: String(decoding: try Data(contentsOf: file), as: UTF8.self)) } catch let e as CocoaError where e.code == .fileReadNoSuchFile { return [] } catch { return nil }
    }

    static func entries(_ mac: String, in text: String) -> [Entry] {
        text.split(separator: "{").compactMap { block in
            var values: [Substring: Substring] = [:]
            for line in block.split(separator: "\n") {
                let pair = line.drop(while: \.isWhitespace).split(separator: "=", maxSplits: 1)
                if pair.count == 2 { values[pair[0]] = pair[1] }
            }
            // "1," is Ethernet.
            guard let card = values["hw_address"]?.split(separator: ",").last, plain(String(card)) == plain(mac), let ip = values["ip_address"], AddressFinder.isUsable(ip),
                  let lease = values["lease"], let until = UInt64(lease.dropFirst(2), radix: 16) else { return nil }
            return Entry(ip: String(ip), until: until)
        }
    }

    /// The file has no zeros before a digit: 6:4e and not 06:4e.
    static func plain(_ mac: String) -> [UInt8?] { mac.split(separator: ":", omittingEmptySubsequences: false).map { UInt8($0, radix: 16) } }
}

enum AddressMethods: MethodFile {
    static let acts: [String: Bool] = ["vm.ip": false]

    @MainActor static func answer(_ request: Request, _ host: VMHost, _ client: String) async throws -> Reply {
        let r: AddressRequest = try request.params.decode()
        try r.check()
        return Reply(try JSONValue(encoding: await until(.now + .seconds(r.wait ?? 0)) { try await known({ host.state }) { try await host.address() } }))
    }

    /// A pause ends the waiting: what is known then is from before, and nothing new comes.
    @MainActor static func known(_ state: () -> VMState, _ ask: () async throws -> VMAddress) async throws -> VMAddress {
        try Paused.refuse("vm.ip", state())
        let found = try await ask()
        try Paused.refuse("vm.ip", state())
        return found
    }

    /// Asks again until there is an address. Any other error is one that waiting does not help.
    @MainActor static func until(_ end: ContinuousClock.Instant, _ ask: () async throws -> VMAddress) async throws -> VMAddress {
        while true {
            do { return try await ask() } catch let e as ViyError where e.code == .addressUnknown {
                guard .now + .milliseconds(300) < end else { throw e }
                try await Task.sleep(for: .milliseconds(300))
            }
        }
    }
}
