import Foundation

/// An IPv4 or IPv6 address.
public struct IPAddress: Hashable, Sendable, CustomStringConvertible {
    let hi, lo: UInt64
    public let isV6: Bool

    init(v4: UInt32) { hi = 0; lo = UInt64(v4); isV6 = false }
    init(hi: UInt64, lo: UInt64) { self.hi = hi; self.lo = lo; isV6 = true }
    public init?(_ text: String) {
        var a = in_addr(), b = in6_addr()
        if inet_pton(AF_INET, text, &a) == 1 { self.init(v4: UInt32(bigEndian: a.s_addr)) } else if inet_pton(AF_INET6, text, &b) == 1 {
            self = withUnsafeBytes(of: &b) { IPAddress(hi: $0.be64(0), lo: $0.be64(8)) }
        } else { return nil }
    }
    var bytes: [UInt8] { isV6 ? Self.be(hi) + Self.be(lo) : Self.be(UInt32(lo)) }
    static func be<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.bigEndian) { Array($0) } }

    public var description: String {
        var out = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN)), raw = bytes
        inet_ntop(isV6 ? AF_INET6 : AF_INET, &raw, &out, socklen_t(out.count))
        return String(decoding: out.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
    /// Multicast and broadcast.
    var isGroup: Bool { isV6 ? hi >> 56 == 0xff : lo >> 28 == 0xe || lo == 0xffff_ffff || lo >> 16 == 0xc0a8 && lo & 0xff == 0xff }
    /// Multicast, broadcast and addresses of the link: talk of the local network, not with a server.
    var isLocalTalk: Bool { isGroup || (isV6 ? hi >> 54 == 0x3fa : lo >> 16 == 0xa9fe) }

    func isIn(_ net: IPAddress, _ bits: Int) -> Bool {
        guard isV6 == net.isV6 else { return false }
        if !isV6 { return bits == 0 || (lo ^ net.lo) >> UInt64(32 - bits) == 0 }
        if bits == 0 { return true }
        if bits <= 64 { return (hi ^ net.hi) >> UInt64(64 - bits) == 0 }
        return hi == net.hi && (lo ^ net.lo) >> UInt64(128 - bits) == 0
    }
}

extension UnsafeRawBufferPointer {
    func be16(_ i: Int) -> UInt16 { UInt16(self[i]) << 8 | UInt16(self[i + 1]) }
    func be32(_ i: Int) -> UInt32 { UInt32(be16(i)) << 16 | UInt32(be16(i + 2)) }
    func be64(_ i: Int) -> UInt64 { UInt64(be32(i)) << 32 | UInt64(be32(i + 4)) }
}

/// The headers of an Ethernet frame with TCP or UDP in it.
struct Packet {
    enum Proto: UInt8 { case tcp = 6, udp = 17 }
    struct Flags: OptionSet { let rawValue: UInt8; static let fin = Flags(rawValue: 1), syn = Flags(rawValue: 2), rst = Flags(rawValue: 4), push = Flags(rawValue: 8), ack = Flags(rawValue: 16) }
    static let link = 14

    var from, to: IPAddress
    var proto: Proto
    var fromPort = 0, toPort = 0
    var flags: Flags = []
    var seq: UInt32 = 0, ack: UInt32 = 0
    /// Where the content lies in the frame.
    var payload = 0..<0

    /// Nil for everything else, for pieces of a split packet, and for what is damaged.
    init?(_ f: UnsafeRawBufferPointer) {
        guard f.count >= Self.link + 20 else { return nil }
        var at = Self.link, end: Int, kind: UInt8
        switch f.be16(12) {
        case 0x0800:
            let head = Int(f[at] & 15) * 4, total = Int(f.be16(at + 2))
            guard f[at] >> 4 == 4, head >= 20, total >= head, at + total <= f.count, f.be16(at + 6) & 0x3fff == 0 else { return nil }
            from = IPAddress(v4: f.be32(at + 12)); to = IPAddress(v4: f.be32(at + 16)); kind = f[at + 9]
            end = at + total; at += head
        case 0x86dd:
            guard f.count >= at + 40, f[at] >> 4 == 6 else { return nil }
            from = IPAddress(hi: f.be64(at + 8), lo: f.be64(at + 16)); to = IPAddress(hi: f.be64(at + 24), lo: f.be64(at + 32)); kind = f[at + 6]
            end = at + 40 + Int(f.be16(at + 4)); at += 40
            guard end <= f.count else { return nil }
            while [0, 43, 60].contains(kind) {
                guard at + 8 <= end else { return nil }
                kind = f[at]; at += Int(f[at + 1]) * 8 + 8
            }
        default: return nil
        }
        guard let p = Proto(rawValue: kind), at + (p == .tcp ? 20 : 8) <= end else { return nil }
        proto = p; fromPort = Int(f.be16(at)); toPort = Int(f.be16(at + 2))
        if p == .udp { payload = at + 8..<end; return }
        let head = Int(f[at + 12] >> 4) * 4
        guard head >= 20, at + head <= end else { return nil }
        seq = f.be32(at + 4); ack = f.be32(at + 8); flags = Flags(rawValue: f[at + 13]); payload = at + head..<end
    }

    /// Both addresses of any IP packet.
    static func ends(_ f: UnsafeRawBufferPointer) -> (from: IPAddress, to: IPAddress)? {
        if f.count >= link + 20, f.be16(12) == 0x0800 { return (IPAddress(v4: f.be32(link + 12)), IPAddress(v4: f.be32(link + 16))) }
        if f.count >= link + 40, f.be16(12) == 0x86dd { return (IPAddress(hi: f.be64(link + 8), lo: f.be64(link + 16)), IPAddress(hi: f.be64(link + 24), lo: f.be64(link + 32))) }
        return nil
    }

    // MARK: Making packets

    private static func sum(_ b: [UInt8], _ start: UInt32 = 0) -> UInt32 {
        var s = start, i = 0
        while i + 1 < b.count { s += UInt32(b[i]) << 8 | UInt32(b[i + 1]); i += 2 }
        if i < b.count { s += UInt32(b[i]) << 8 }
        return s
    }
    private static func fold(_ s: UInt32) -> [UInt8] { var s = s; while s > 0xffff { s = s & 0xffff + s >> 16 }; return IPAddress.be(~UInt16(s)) }

    /// A whole frame. `like` gives the Ethernet addresses, which `back` turns round. `check` is where the segment has its checksum.
    private static func frame(like f: UnsafeRawBufferPointer, back: Bool, from: IPAddress, to: IPAddress, kind: UInt8, _ segment: [UInt8], check: Int, pseudo: Bool = true) -> [UInt8] {
        var s = segment
        let start = pseudo ? sum(from.bytes + to.bytes + IPAddress.be(UInt32(s.count)) + [0, 0, 0, kind]) : 0
        var c = fold(sum(s, start))
        if kind == Proto.udp.rawValue, c == [0, 0] { c = [255, 255] }
        s[check] = c[0]; s[check + 1] = c[1]
        let link = (back ? Array(f[6..<12]) + Array(f[0..<6]) : Array(f[0..<12])) + (from.isV6 ? [0x86, 0xdd] : [8, 0])
        if from.isV6 { return link + [0x60, 0, 0, 0] + IPAddress.be(UInt16(s.count)) + [kind, 64] + from.bytes + to.bytes + s }
        var ip: [UInt8] = [0x45, 0] + IPAddress.be(UInt16(20 + s.count)) + [0, 0, 0x40, 0, 64, kind, 0, 0] + from.bytes + to.bytes
        let h = fold(sum(ip)); ip[10] = h[0]; ip[11] = h[1]
        return link + ip + s
    }

    private static func tcp(_ from: Int, _ to: Int, seq: UInt32, ack: UInt32, _ flags: Flags) -> [UInt8] {
        IPAddress.be(UInt16(from)) + IPAddress.be(UInt16(to)) + IPAddress.be(seq) + IPAddress.be(ack) + [0x50, flags.rawValue, 0, 0, 0, 0, 0, 0]
    }

    /// "Connection refused", or its end, for whoever sent this packet.
    func resetBack(_ f: UnsafeRawBufferPointer) -> [UInt8] {
        let next = seq &+ UInt32(payload.count) &+ (flags.contains(.syn) ? 1 : 0) &+ (flags.contains(.fin) ? 1 : 0)
        let s = flags.contains(.ack) ? Self.tcp(toPort, fromPort, seq: ack, ack: next, [.rst, .ack]) : Self.tcp(toPort, fromPort, seq: 0, ack: next, [.rst, .ack])
        return Self.frame(like: f, back: true, from: to, to: from, kind: Proto.tcp.rawValue, s, check: 16)
    }
    /// The end of the connection for whom the packet was meant.
    func resetOn(_ f: UnsafeRawBufferPointer) -> [UInt8] {
        Self.frame(like: f, back: false, from: from, to: to, kind: Proto.tcp.rawValue, Self.tcp(fromPort, toPort, seq: seq, ack: ack, [.rst, .ack]), check: 16)
    }
    func udpBack(_ f: UnsafeRawBufferPointer, _ content: [UInt8]) -> [UInt8] {
        let s = IPAddress.be(UInt16(toPort)) + IPAddress.be(UInt16(fromPort)) + IPAddress.be(UInt16(8 + content.count)) + [0, 0] + content
        return Self.frame(like: f, back: true, from: to, to: from, kind: Proto.udp.rawValue, s, check: 6)
    }
    /// "Port unreachable": how a UDP packet is refused.
    func unreachableBack(_ f: UnsafeRawBufferPointer) -> [UInt8] {
        let end = min(payload.upperBound, to.isV6 ? Self.link + 1200 : payload.lowerBound + 8), old = Array(f[Self.link..<end])
        let s: [UInt8] = (to.isV6 ? [1, 4] : [3, 3]) + [0, 0, 0, 0, 0, 0] + old
        return Self.frame(like: f, back: true, from: to, to: from, kind: to.isV6 ? 58 : 1, s, check: 2, pseudo: to.isV6)
    }

    /// Whether the checksums are right; for tests.
    static func isWhole(_ frame: [UInt8]) -> Bool {
        let v6 = frame[12] == 0x86, head = link + (v6 ? 40 : 20), kind = v6 ? frame[20] : frame[23]
        if !v6, fold(sum(Array(frame[link..<head]))) != [0, 0] { return false }
        let s = Array(frame[head...]), ends = v6 ? Array(frame[22..<54]) : Array(frame[26..<34])
        return fold(sum(s, kind == 1 ? 0 : sum(ends + IPAddress.be(UInt32(s.count)) + [0, 0, 0, kind]))) == [0, 0]
    }
}
