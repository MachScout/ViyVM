import Foundation
import Testing
@testable import ViyNetwork
import ViyProtocol

/// Frames as a VM makes them.
enum Make {
    static let link: [UInt8] = [2, 0, 0, 0, 0, 1, 2, 0, 0, 0, 0, 2]
    static func be(_ v: Int) -> [UInt8] { IPAddress.be(UInt16(v)) }

    static func ip(_ from: String, _ to: String, _ kind: UInt8, _ s: [UInt8]) -> [UInt8] {
        let a = IPAddress(from)!, b = IPAddress(to)!
        if a.isV6 { return link + [0x86, 0xdd, 0x60, 0, 0, 0] + be(s.count) + [kind, 64] + a.bytes + b.bytes + s }
        return link + [8, 0, 0x45, 0] + be(20 + s.count) + [0, 0, 0x40, 0, 64, kind, 0, 0] + a.bytes + b.bytes + s
    }
    static func udp(_ from: String, _ fp: Int, _ to: String, _ tp: Int, _ content: [UInt8]) -> [UInt8] { ip(from, to, 17, be(fp) + be(tp) + be(8 + content.count) + [0, 0] + content) }
    static func tcp(_ from: String, _ fp: Int, _ to: String, _ tp: Int, seq: UInt32, ack: UInt32 = 0, _ flags: Packet.Flags, _ content: [UInt8] = []) -> [UInt8] {
        ip(from, to, 6, be(fp) + be(tp) + IPAddress.be(seq) + IPAddress.be(ack) + [0x50, flags.rawValue, 0xff, 0xff, 0, 0, 0, 0] + content)
    }
    static func question(_ name: String, type: Int = 1, id: Int = 7) -> [UInt8] {
        be(id) + [1, 0, 0, 1, 0, 0, 0, 0, 0, 0] + name.split(separator: ".").flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) } + [0] + be(type) + [0, 1]
    }
    static func answer(_ name: String, _ addresses: [String], id: Int = 7) -> [UInt8] {
        let q = question(name, id: id)
        return q.withUnsafeBytes { m in DNSMessage(m)!.answer(m, code: 0, addresses: addresses.map { IPAddress($0)! }) }
    }
}

extension Array where Element == UInt8 {
    var packet: Packet? { withUnsafeBytes { Packet($0) } }
    var dns: DNSMessage? { packet.flatMap { p in withUnsafeBytes { DNSMessage(UnsafeRawBufferPointer(rebasing: $0[p.payload])) } } }
}

@Suite struct PacketTests {
    @Test func addresses() {
        #expect(IPAddress("192.168.64.21")?.description == "192.168.64.21")
        #expect(IPAddress("2606:4700:4700::1111")?.description == "2606:4700:4700::1111")
        #expect(IPAddress("1.2.3") == nil && IPAddress("") == nil && IPAddress("1.2.3.4.5") == nil)
        #expect(IPAddress("10.1.2.3")!.isIn(IPAddress("10.0.0.0")!, 8) && !IPAddress("11.1.2.3")!.isIn(IPAddress("10.0.0.0")!, 8))
        #expect(IPAddress("1.2.3.4")!.isIn(IPAddress("0.0.0.0")!, 0) && !IPAddress("::1")!.isIn(IPAddress("0.0.0.0")!, 0))
        #expect(IPAddress("fd00:1::5")!.isIn(IPAddress("fd00:1::")!, 64) && !IPAddress("fd00:1::5")!.isIn(IPAddress("fd00:1::4")!, 128))
        #expect(IPAddress("224.0.0.251")!.isLocalTalk && IPAddress("ff02::fb")!.isLocalTalk && !IPAddress("1.1.1.1")!.isLocalTalk)
    }

    @Test(arguments: [("192.168.64.2", "93.184.216.34"), ("fd00::2", "2606:2800:220:1::1")]) func answersAreWhole(_ from: String, _ to: String) throws {
        let syn = Make.tcp(from, 50_000, to, 443, seq: 99, .syn)
        let refused = syn.withUnsafeBytes { f in Packet(f)!.resetBack(f) }
        let p = try #require(refused.packet)
        #expect(Packet.isWhole(refused) && p.flags == [.rst, .ack] && p.ack == 100 && p.from.description == to && p.toPort == 50_000)
        #expect(Array(refused[0..<6]) == Array(syn[6..<12]))

        let data = Make.tcp(from, 50_000, to, 443, seq: 100, ack: 500, [.ack, .push], [1, 2, 3])
        let back = data.withUnsafeBytes { f in Packet(f)!.resetBack(f) }, on = data.withUnsafeBytes { f in Packet(f)!.resetOn(f) }
        #expect(Packet.isWhole(back) && back.packet?.seq == 500 && back.packet?.ack == 103)
        #expect(Packet.isWhole(on) && on.packet?.seq == 100 && on.packet?.toPort == 443)

        for content in [[UInt8](), [1], [1, 2, 3, 4]] {
            let q = Make.udp(from, 1234, to, 53, [9, 9])
            #expect(Packet.isWhole(q.withUnsafeBytes { f in Packet(f)!.udpBack(f, content) }))
            #expect(Packet.isWhole(q.withUnsafeBytes { f in Packet(f)!.unreachableBack(f) }))
        }
    }

    /// Whatever a VM sends, reading it must not go past the end.
    @Test func damagedFramesAreHarmless() {
        var g = SystemRandomNumberGenerator()
        let good = [Make.tcp("10.0.0.2", 5, "1.2.3.4", 443, seq: 1, .ack, Real.hello), Make.udp("10.0.0.2", 5, "1.2.3.4", 53, Real.answer),
                    Make.udp("fd00::2", 5, "fd00::1", 53, Make.question("a.b"))]
        let engine = NetworkEngine()
        for f in good {
            for n in 0..<f.count { Array(f[0..<n]).withUnsafeBytes { engine.take(.out, $0, now: 0); engine.take(.back, $0, now: 0) } }
            for _ in 0..<3000 {
                var x = f
                for _ in 0..<Int.random(in: 1...4, using: &g) { x[Int.random(in: 12..<x.count, using: &g)] = .random(in: 0...255, using: &g) }
                x.withUnsafeBytes { engine.take(.out, $0, now: 0); engine.take(.back, $0, now: 0) }
            }
        }
    }
}

@Suite struct NameTests {
    @Test func realAnswer() throws {
        let m = try #require(Real.answer.withUnsafeBytes { DNSMessage($0) })
        #expect(m.isAnswer && m.name == "www.apple.com" && m.type == 1 && m.code == 0)
        #expect(m.records.contains { $0.type == 5 } && m.records.contains { !$0.addresses.isEmpty })
    }

    @Test func ownAnswers() throws {
        let q = Make.question("API.example.com")
        let a = try #require(q.withUnsafeBytes { m in DNSMessage(m)!.answer(m, code: 0, addresses: [IPAddress("10.0.0.5")!, IPAddress("::1")!]) }.withUnsafeBytes { DNSMessage($0) })
        #expect(a.id == 7 && a.name == "api.example.com" && a.records.map(\.text) == ["10.0.0.5"])
        // The kind HTTPS gets an empty answer, or it would tell the true address.
        let h = Make.question("a.com", type: 65).withUnsafeBytes { m in DNSMessage(m)!.answer(m, code: 0, addresses: [IPAddress("10.0.0.5")!]) }.withUnsafeBytes { DNSMessage($0)! }
        #expect(h.code == 0 && h.records.isEmpty && h.isAnswer)
    }

    @Test func greetings() {
        #expect(Greeting.read(Real.hello) == .name("api.example.com"))
        for n in 0..<Real.hello.count where Greeting.read(Array(Real.hello[0..<n])) != .more { #expect(Greeting.read(Array(Real.hello[0..<n])) == .name("api.example.com")); break }
        #expect(Greeting.read(Array("GET / HTTP/1.1\r\nAccept: */*\r\nHost: Example.com:8080\r\n\r\n".utf8)) == .name("example.com"))
        #expect(Greeting.read(Array("GET / HTTP/1.1\r\nHos".utf8)) == .more)
        #expect(Greeting.read(Array("GET / HTTP/1.0\r\n\r\n".utf8)) == .none)
        #expect(Greeting.read(Array("GET / HTTP/1.1\r\nHost: 1.2.3.4\r\n\r\n".utf8)) == .none)
        #expect(Greeting.read(Array("SSH-2.0-x\r\n".utf8)) == .none && Greeting.read([]) == .more)
    }

    @Test func namesAreCleaned() {
        let q = Make.question("a\u{1b}[2J.com")
        #expect(q.withUnsafeBytes { DNSMessage($0) }?.name == "a?[2j.com")
        // A name that points at itself.
        let loop = Make.be(7) + [1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0xc0, 12, 0, 1, 0, 1]
        #expect(loop.withUnsafeBytes { DNSMessage($0) } == nil)
    }
}
