import Foundation
import ViyProtocol

/// Whom a rule is about.
enum HostPattern: Equatable {
    case name(String), under(String), net(IPAddress, Int)

    init(_ text: String) throws {
        let t = text.lowercased()
        func bad() -> ViyError { ViyError(.badRequest, "\"\(text)\" is no server name, address or network.", hint: "For example api.example.com, *.example.com, 10.1.2.3 or 10.0.0.0/8.") }
        let parts = t.split(separator: "/", omittingEmptySubsequences: false)
        if let a = IPAddress(String(parts[0])) {
            let most = a.isV6 ? 128 : 32
            guard parts.count <= 2, let bits = parts.count == 2 ? Int(parts[1]) : most, (0...most).contains(bits) else { throw bad() }
            self = .net(a, bits); return
        }
        var name = t.hasSuffix(".") ? String(t.dropLast()) : t
        let wide = name.hasPrefix("*.")
        if wide { name.removeFirst(2) }
        guard !name.isEmpty, name.utf8.count <= 253, name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ p in
            (1...63).contains(p.utf8.count) && p.utf8.allSatisfy { (0x61...0x7a).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2d || $0 == 0x5f }
        }), !name.utf8.allSatisfy({ (0x30...0x39).contains($0) || $0 == 0x2e }) else { throw bad() }
        self = wide ? .under("." + name) : .name(name)
    }

    var isName: Bool { if case .net = self { false } else { true } }
    func fits(_ name: String) -> Bool {
        switch self {
        case .name(let n): name == n
        case .under(let end): name.hasSuffix(end)
        case .net: false
        }
    }
    func fits(_ a: IPAddress) -> Bool { if case .net(let n, let bits) = self { a.isIn(n, bits) } else { false } }
}

extension NetworkRules {
    /// The rules after a change. Everything is checked first, so a bad change does nothing.
    public func applying(_ c: NetworkChange) throws -> NetworkRules {
        var r = c.reset == true ? NetworkRules() : self
        if let p = c.preset { r.delay = p.delay; r.loss = p.loss; r.down = p.down; r.up = p.up }
        func within(_ v: Double?, _ most: Double, _ what: String) throws -> Double? {
            guard let v else { return nil }
            guard v >= 0, v <= most else { throw ViyError(.badRequest, "\(what) must be 0 to \(Int(most)).") }
            return v
        }
        func speed(_ v: Int?, _ old: Int?, _ what: String) throws -> Int? {
            guard let v else { return old }
            guard v == 0 || (8...10_000_000).contains(v) else { throw ViyError(.badRequest, "\(what) must be 8 to 10000000 kbit/s, or 0 for no limit.") }
            return v == 0 ? nil : v
        }
        r.offline = c.offline ?? r.offline; r.forcePlainDNS = c.forcePlainDNS ?? r.forcePlainDNS
        r.delay = try within(c.delay, 60_000, "delay") ?? r.delay; r.dnsDelay = try within(c.dnsDelay, 60_000, "The delay of DNS") ?? r.dnsDelay
        r.loss = try within(c.loss, 100, "loss") ?? r.loss; r.dnsLoss = try within(c.dnsLoss, 100, "The loss of DNS") ?? r.dnsLoss
        r.down = try speed(c.down, r.down, "down"); r.up = try speed(c.up, r.up, "up")

        for name in c.remove ?? [] {
            let n = name.lowercased(), before = r.block.count + r.dns.count
            r.block.removeAll { $0.host == n }; r.dns.removeAll { $0.name == n }
            guard r.block.count + r.dns.count < before else { throw ViyError(.badRequest, "There is no rule for \(name).") }
        }
        for var b in c.block ?? [] {
            _ = try HostPattern(b.host)
            guard b.port == nil || (1...65_535).contains(b.port!) else { throw ViyError(.badRequest, "A port is 1 to 65535.") }
            b.host = b.host.lowercased()
            r.block.removeAll { $0.host == b.host && $0.port == b.port }; r.block.append(b)
        }
        for var d in c.dns ?? [] {
            guard try HostPattern(d.name).isName else { throw ViyError(.badRequest, "A rule for DNS needs a name, not an address.") }
            d.name = d.name.lowercased()
            let a = d.addresses ?? []
            guard (d.answer == .addresses) == !a.isEmpty, a.count <= 16 else { throw ViyError(.badRequest, d.answer == .addresses ? "Give 1 to 16 addresses." : "Only the answer addresses takes addresses.") }
            if let bad = a.first(where: { IPAddress($0) == nil }) { throw ViyError(.badRequest, "\"\(bad)\" is no address.") }
            r.dns.removeAll { $0.name == d.name }; r.dns.append(d)
        }
        guard r.block.count + r.dns.count <= 1000 else { throw ViyError(.badRequest, "At most 1000 rules.") }
        return r
    }
}

/// Which rules are about a line of the log, for a person who wants to take one back.
extension BlockRule {
    /// Without a port, as for a question to DNS, a rule for one port counts too.
    public func fits(host: String?, address: String?, port: Int?) -> Bool {
        guard let h = try? HostPattern(self.host), self.port == nil || port == nil || self.port == port else { return false }
        return host.map { h.fits($0.lowercased()) } ?? false || address.flatMap(IPAddress.init).map(h.fits) ?? false
    }
}
extension DNSRule {
    public func fits(_ name: String) -> Bool { (try? HostPattern(self.name))?.fits(name.lowercased()) ?? false }
}

/// The rules in the form that packets are compared with.
struct Compiled {
    struct Block { var host: HostPattern, port: Int?, how: BlockRule.How }
    struct Answer { var name: HostPattern, answer: DNSRule.Answer, addresses: [IPAddress] }
    var block: [Block], dns: [Answer]
    let namesMatter: Bool

    init(_ r: NetworkRules) {
        block = r.block.compactMap { b in (try? HostPattern(b.host)).map { Block(host: $0, port: b.port, how: b.how ?? .refuse) } }
        dns = r.dns.compactMap { d in (try? HostPattern(d.name)).map { Answer(name: $0, answer: d.answer, addresses: (d.addresses ?? []).compactMap(IPAddress.init)) } }
        if r.forcePlainDNS {
            // After the person's own rules, which win.
            for n in ["0.0.0.0/0", "::/0"] { block.append(Block(host: try! HostPattern(n), port: 853, how: .refuse)) }
            for a in Self.openResolvers { block.append(Block(host: try! HostPattern(a), port: 443, how: .refuse)) }
            for n in Self.encryptedDNS {
                block.append(Block(host: try! HostPattern(n), port: 443, how: .refuse))
                dns.append(Answer(name: try! HostPattern(n), answer: .notFound, addresses: []))
            }
        }
        namesMatter = block.contains { $0.host.isName }
    }

    private static let openResolvers = ["8.8.8.8", "8.8.4.4", "1.1.1.1", "1.0.0.1", "9.9.9.9", "149.112.112.112", "208.67.222.222", "208.67.220.220",
                                        "2001:4860:4860::8888", "2001:4860:4860::8844", "2606:4700:4700::1111", "2606:4700:4700::1001", "2620:fe::fe", "2620:fe::9"]
    /// Servers of DNS over HTTPS; names by which macOS and Firefox ask whether to use it; and iCloud Private Relay, which hides names too.
    private static let encryptedDNS = ["dns.google", "cloudflare-dns.com", "*.cloudflare-dns.com", "one.one.one.one", "dns.quad9.net", "*.quad9.net", "doh.opendns.com", "*.nextdns.io",
                                       "dns.adguard-dns.com", "doh.cleanbrowsing.org", "doh.dns.apple.com", "_dns.resolver.arpa", "use-application-dns.net", "mask.icloud.com", "mask-h2.icloud.com"]
}
