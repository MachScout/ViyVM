import Foundation

/// A question or an answer of DNS, as far as the log and the rules need it.
struct DNSMessage {
    struct Record { var name: String, type: Int, text: String, addresses: [IPAddress] = [] }
    var id: UInt16, isAnswer: Bool, code: Int
    var name: String, type: Int
    var records: [Record] = []
    /// End of the question in the message.
    private var questionEnd = 12

    static let types = [1: "A", 2: "NS", 5: "CNAME", 6: "SOA", 12: "PTR", 15: "MX", 16: "TXT", 28: "AAAA", 33: "SRV", 64: "SVCB", 65: "HTTPS"]
    static func typeName(_ t: Int) -> String { types[t] ?? "TYPE\(t)" }

    init?(_ m: UnsafeRawBufferPointer) {
        guard m.count >= 17, m.be16(4) == 1 else { return nil }
        id = m.be16(0); isAnswer = m[2] & 0x80 != 0; code = Int(m[3] & 15)
        guard m[2] >> 3 & 15 == 0, let (n, after) = Self.name(m, 12), after + 4 <= m.count else { return nil }
        name = n; type = Int(m.be16(after)); questionEnd = after + 4
        var at = questionEnd
        for _ in 0..<min(64, Int(m.be16(6))) {
            guard let (n, after) = Self.name(m, at), after + 10 <= m.count else { return }
            let t = Int(m.be16(after)), size = Int(m.be16(after + 8)), data = after + 10
            guard data + size <= m.count else { return }
            var r = Record(name: n, type: t, text: Self.typeName(t))
            switch (t, size) {
            case (1, 4): r.addresses = [IPAddress(v4: m.be32(data))]
            case (28, 16): r.addresses = [IPAddress(hi: m.be64(data), lo: m.be64(data + 8))]
            case (5, _), (2, _), (12, _): if let (n, _) = Self.name(m, data) { r.text = n }
            case (65, _): r.addresses = Self.hints(m, data..<data + size)
            default: break
            }
            if t != 65, let a = r.addresses.first { r.text = a.description }
            records.append(r); at = data + size
        }
    }

    /// Addresses in an HTTPS record; an application may connect to them without another question.
    private static func hints(_ m: UnsafeRawBufferPointer, _ r: Range<Int>) -> [IPAddress] {
        guard r.count > 2, let (_, start) = name(m, r.lowerBound + 2) else { return [] }
        var at = start, out: [IPAddress] = []
        while at + 4 <= r.upperBound {
            let key = m.be16(at), n = Int(m.be16(at + 2)); at += 4
            guard at + n <= r.upperBound else { break }
            if key == 4 { out += stride(from: at, to: at + n / 4 * 4, by: 4).map { IPAddress(v4: m.be32($0)) } }
            if key == 6 { out += stride(from: at, to: at + n / 16 * 16, by: 16).map { IPAddress(hi: m.be64($0), lo: m.be64($0 + 8)) } }
            at += n
        }
        return out
    }

    /// Lower case, and only letters that can do no harm when printed: names come from the VM and from strangers.
    private static func name(_ m: UnsafeRawBufferPointer, _ start: Int) -> (String, Int)? {
        var at = start, end: Int?, parts: [String] = [], jumps = 0
        while at < m.count {
            let n = Int(m[at])
            if n == 0 { return (parts.isEmpty ? "." : parts.joined(separator: "."), end ?? at + 1) }
            if n & 0xc0 == 0xc0 {
                guard at + 1 < m.count, jumps < 16 else { return nil }
                if end == nil { end = at + 2 }
                jumps += 1; at = (n & 0x3f) << 8 | Int(m[at + 1]); continue
            }
            guard n < 64, at + 1 + n <= m.count, parts.count < 128 else { return nil }
            parts.append(clean(m[at + 1..<at + 1 + n])); at += 1 + n
        }
        return nil
    }
    static func clean(_ b: some Sequence<UInt8>) -> String {
        String(decoding: b.map { (0x41...0x5a).contains($0) ? $0 + 32 : (0x21...0x7e).contains($0) ? $0 : 0x3f }, as: UTF8.self)
    }

    /// Says how a question is answered here. Addresses of the other kind give an answer without records.
    func answer(_ m: UnsafeRawBufferPointer, code: Int, addresses: [IPAddress] = []) -> [UInt8] {
        let fit = addresses.filter { type == ($0.isV6 ? 28 : 1) }
        var out = Array(m[0..<2]) + [0x80 | m[2] & 1, 0x80 | UInt8(code)] + [0, 1] + IPAddress.be(UInt16(fit.count)) + [0, 0, 0, 0] + Array(m[12..<questionEnd])
        // A short life, so that the next change of the rules is soon seen.
        for a in fit { out += [0xc0, 12] + IPAddress.be(UInt16(type)) + [0, 1, 0, 0, 0, 5] + IPAddress.be(UInt16(a.bytes.count)) + a.bytes }
        return out
    }
}

/// The name of the server at the beginning of TLS or HTTP.
enum Greeting: Equatable {
    case more, name(String), none

    static func read(_ b: [UInt8]) -> Greeting { b.withUnsafeBytes { read($0) } }
    private static func read(_ b: UnsafeRawBufferPointer) -> Greeting {
        guard let first = b.first else { return .more }
        if first == 0x16 { return tls(b) }
        guard (0x41...0x5a).contains(first) else { return .none }
        let text = String(decoding: b.prefix(4096), as: UTF8.self)
        let verbs = ["GET ", "POST ", "HEAD ", "PUT ", "DELETE ", "PATCH ", "OPTIONS ", "CONNECT "]
        guard verbs.contains(where: { text.hasPrefix($0) || $0.hasPrefix(text) }) else { return .none }
        for line in text.components(separatedBy: "\r\n").dropFirst() where line.lowercased().hasPrefix("host:") {
            guard text.contains(line + "\r\n") else { return .more }
            return host(Array(line.dropFirst(5).utf8.filter { $0 != 0x20 }))
        }
        return text.contains("\r\n\r\n") || b.count > 4096 ? .none : .more
    }
    private static func host(_ b: [UInt8]) -> Greeting {
        var s = DNSMessage.clean(b)
        if !s.hasPrefix("["), let i = s.lastIndex(of: ":") { s = String(s[..<i]) }
        if s.hasSuffix(".") { s.removeLast() }
        return s.isEmpty || s.hasPrefix("[") || IPAddress(s) != nil ? .none : .name(s)
    }

    private static func tls(_ b: UnsafeRawBufferPointer) -> Greeting {
        // The message may lie in several records.
        var m: [UInt8] = [], at = 0
        while at + 5 <= b.count {
            guard b[at] == 0x16, b[at + 1] == 3 else { return .none }
            let n = Int(b.be16(at + 3)); m += b[min(at + 5, b.count)..<min(at + 5 + n, b.count)]; at += 5 + n
        }
        guard m.count >= 4 else { return .more }
        guard m[0] == 1 else { return .none }
        let whole = 4 + (Int(m[1]) << 16 | Int(m[2]) << 8 | Int(m[3]))
        guard whole < 60_000 else { return .none }
        return m.withUnsafeBytes { m in
            let end = min(whole, m.count), short: Greeting = m.count < whole ? .more : .none
            var i = 4 + 34
            guard i < end else { return short }; i += 1 + Int(m[i])
            guard i + 2 <= end else { return short }; i += 2 + Int(m.be16(i))
            guard i < end else { return short }; i += 1 + Int(m[i])
            guard i + 2 <= end else { return short }; i += 2
            while i + 4 <= end {
                let kind = m.be16(i), n = Int(m.be16(i + 2))
                guard i + 4 + n <= end else { return short }
                if kind == 0 {
                    guard n >= 5, m[i + 6] == 0, case let k = Int(m.be16(i + 7)), 5 + k <= n else { return .none }
                    return host(Array(m[i + 9..<i + 9 + k]))
                }
                i += 4 + n
            }
            return short
        }
    }
}
