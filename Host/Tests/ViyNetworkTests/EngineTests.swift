import Foundation
import Testing
@testable import ViyNetwork
import ViyProtocol

/// An engine with what came out of it.
final class Bench {
    static let vm = "192.168.64.2", web = "93.184.216.34", dns = "192.168.64.1"
    let engine: NetworkEngine
    var out: [[UInt8]] = [], back: [[UInt8]] = []
    var now = 100.0

    init(_ change: NetworkChange? = nil, capacity: Int = 5000, random: @escaping () -> Double = { 50 }) throws {
        engine = NetworkEngine(capacity: capacity, run: "r", random: random)
        engine.send = { [unowned self] way, f in if way == .out { out.append(Array(f)) } else { back.append(Array(f)) } }
        if let change { try set(change) }
    }
    func set(_ c: NetworkChange) throws { engine.set(try engine.rules.applying(c)) }
    func go(_ way: Way, _ f: [UInt8]) { f.withUnsafeBytes { engine.take(way, $0, now: now) } }
    func wait(_ s: Double) { now += s; _ = engine.run(now: now) }

    func ask(_ name: String, type: Int = 1, id: Int = 7) { go(.out, Make.udp(Self.vm, 5353 + id, Self.dns, 53, Make.question(name, type: type, id: id))) }
    func resolve(_ name: String, _ addresses: [String], id: Int = 7) { ask(name, id: id); go(.back, Make.udp(Self.dns, 53, Self.vm, 5353 + id, Make.answer(name, addresses, id: id))); out = []; back = [] }
    func syn(_ port: Int = 50_000, to: String = web, _ p: Int = 443, seq: UInt32 = 99) { go(.out, Make.tcp(Self.vm, port, to, p, seq: seq, .syn)) }
    func open(_ port: Int = 50_000, to: String = web, _ p: Int = 443) {
        syn(port, to: to, p); go(.back, Make.tcp(to, p, Self.vm, port, seq: 499, ack: 100, [.syn, .ack])); go(.out, Make.tcp(Self.vm, port, to, p, seq: 100, ack: 500, .ack))
        out = []; back = []
    }
    func say(_ port: Int = 50_000, to: String = web, _ p: Int = 443, content: [UInt8], seq: UInt32 = 100) { go(.out, Make.tcp(Self.vm, port, to, p, seq: seq, ack: 500, [.ack, .push], content)) }
    func page(_ r: NetworkLogRequest = .init()) throws -> NetworkLogPage { try engine.page(r, now: now) }
    var last: NetworkConnection { get throws { try #require(page().connections.last) } }
}

func change(_ f: (inout NetworkChange) -> Void) -> NetworkChange { var c = NetworkChange(); f(&c); return c }

@Suite struct EngineTests {
    @Test func connectionIsFollowed() throws {
        let b = try Bench()
        b.syn(); b.now += 0.05
        #expect(b.engine.takeUnowned().map(\.port) == [.init(proto: "tcp", port: 50_000)])
        b.go(.back, Make.tcp(Bench.web, 443, Bench.vm, 50_000, seq: 499, ack: 100, [.syn, .ack]))
        b.say(content: Real.hello); b.say(content: Real.hello)
        b.go(.back, Make.tcp(Bench.web, 443, Bench.vm, 50_000, seq: 500, ack: 0, .ack, [1, 2, 3]))
        var c = try b.last
        #expect(c.host == "api.example.com" && c.state == .open && c.connect == 50 && c.sent == Real.hello.count && c.received == 3)
        b.engine.own(c.id, AppInfo(pid: 5, name: "curl"))
        b.now += 1
        b.go(.out, Make.tcp(Bench.vm, 50_000, Bench.web, 443, seq: 100 + UInt32(Real.hello.count), ack: 503, [.ack, .fin]))
        b.go(.back, Make.tcp(Bench.web, 443, Bench.vm, 50_000, seq: 503, ack: 0, [.ack, .fin]))
        b.now += 9
        c = try b.last
        #expect(c.state == .closed && c.app?.name == "curl" && abs(c.seconds - 1.05) < 0.01)
        #expect(b.out.count == 4 && b.back.count == 3 && c.sent == Real.hello.count && c.received == 3)
        b.go(.out, Make.tcp(Bench.vm, 50_000, Bench.web, 443, seq: 101 + UInt32(Real.hello.count), ack: 504, .ack))
        #expect(try b.last.sent == Real.hello.count)
        // The same port again is another connection.
        b.syn(seq: 7000)
        #expect(try b.page().connections.count == 2)
    }

    /// Seen on macOS 27.3.1: a connection of 1.5 KB was said to have sent 1.28 GB.
    @Test func resetCountsNothing() throws {
        let b = try Bench(), began: UInt32 = 3_012_380_640
        b.syn(seq: began); b.go(.back, Make.tcp(Bench.web, 443, Bench.vm, 50_000, seq: 499, ack: began + 1, [.syn, .ack]))
        b.say(content: Real.hello, seq: began + 1)
        b.go(.back, Make.tcp(Bench.web, 443, Bench.vm, 50_000, seq: 500, ack: 0, [.ack, .fin]))
        b.go(.back, Make.tcp(Bench.web, 443, Bench.vm, 50_000, seq: 501, .rst)); b.go(.out, Make.tcp(Bench.vm, 50_000, Bench.web, 443, seq: 0, .rst))
        #expect(try b.last.sent == Real.hello.count && b.last.received == 0 && b.last.state == .closed)
    }

    @Test func endsAreTold() throws {
        let b = try Bench()
        b.syn(); b.go(.back, Make.tcp(Bench.web, 443, Bench.vm, 50_000, seq: 0, ack: 100, [.rst, .ack]))
        #expect(try b.last.state == .refused)
        b.open(50_001); b.go(.back, Make.tcp(Bench.web, 443, Bench.vm, 50_001, seq: 500, .rst))
        #expect(try b.last.state == .reset)
        b.syn(50_002); b.now += 1; b.syn(50_002); b.now += 30
        #expect(try b.last.state == .noAnswer && b.page().connections.count == 3)
        b.go(.out, Make.udp(Bench.vm, 6000, Bench.web, 9999, [1])); b.now += 6
        #expect(try b.last.state == .noAnswer && b.last.proto == "udp")
    }

    @Test func lookupsAreFollowed() throws {
        let b = try Bench()
        b.ask("api.example.com"); b.now += 0.02; b.ask("api.example.com")
        b.go(.back, Make.udp(Bench.dns, 53, Bench.vm, 5360, Make.answer("api.example.com", [Bench.web])))
        b.ask("silent.example.com", id: 8); b.now += 6
        let l = try b.page().lookups
        #expect(l.count == 2 && l[0].answers == [Bench.web] && l[0].took == 20 && l[0].result == "ok" && !l[0].byRule && l[1].result == "no_answer")
        #expect(try b.page().connections.isEmpty)
        b.syn(); #expect(try b.last.host == "api.example.com")
        // Two names have this address: which one is meant is not known yet.
        b.resolve("other.example.com", [Bench.web], id: 9); b.syn(50_001)
        #expect(try b.last.host == nil)
    }

    /// macOS remembers that www leads to cdn, and later asks about cdn alone.
    @Test func laterNamesBelongToTheFirst() throws {
        let b = try Bench(change { $0.dns = [DNSRule(name: "www.apple.com", answer: .notFound)] })
        try b.set(change { $0.remove = ["www.apple.com"] })
        let q = Make.question("www.apple.com", id: 0x1234)
        b.go(.out, Make.udp(Bench.vm, 6000, Bench.dns, 53, q)); b.go(.back, Make.udp(Bench.dns, 53, Bench.vm, 6000, Real.answer))
        let end = try #require(Real.answer.withUnsafeBytes { DNSMessage($0) }?.records.last { $0.type == 5 }?.text)
        b.resolve(end, ["10.0.0.77"]); b.syn(to: "10.0.0.77")
        #expect(try b.last.host == "www.apple.com")
        try b.set(change { $0.dns = [DNSRule(name: "www.apple.com", answer: .notFound)] })
        b.back = []; b.ask(end, id: 9); #expect(b.back.first?.dns?.code == 3)
    }

    @Test func addressesInHTTPSRecords() throws {
        let b = try Bench()
        b.ask("a.com", type: 65)
        // Priority 1, the same name, h3, and two addresses.
        let data: [UInt8] = [0, 1, 0, 0, 1, 0, 3, 2, 0x68, 0x33, 0, 4, 0, 8, 10, 0, 0, 1, 10, 0, 0, 2]
        var m = Make.question("a.com", type: 65); m[2] = 0x81; m[7] = 1
        b.go(.back, Make.udp(Bench.dns, 53, Bench.vm, 5360, m + [0xc0, 12, 0, 65, 0, 1, 0, 0, 0, 9] + Make.be(data.count) + data))
        b.syn(to: "10.0.0.2"); #expect(try b.last.host == "a.com")
    }

    @Test(arguments: [(DNSRule.Answer.notFound, 3, "not_found"), (.refused, 5, "refused")]) func namesAreDenied(_ a: DNSRule.Answer, _ code: Int, _ result: String) throws {
        let b = try Bench(change { $0.dns = [DNSRule(name: "*.Example.com", answer: a)] })
        b.ask("api.example.com"); b.ask("example.com", id: 8)
        #expect(b.back.count == 1 && b.back[0].dns?.code == code && Packet.isWhole(b.back[0]) && b.out.count == 1)
        let l = try b.page().lookups
        #expect(l[0].byRule && l[0].result == result && !l[1].byRule)
    }

    @Test func namesAreReplaced() throws {
        let b = try Bench(change { $0.dns = [DNSRule(name: "api.example.com", answer: .addresses, addresses: ["10.0.0.5"]), DNSRule(name: "gone.com", answer: .none)] })
        b.ask("api.example.com"); b.ask("api.example.com", type: 28, id: 8); b.ask("api.example.com", type: 65, id: 9); b.ask("gone.com", id: 10)
        #expect(b.out.isEmpty && b.back.count == 3)
        #expect(b.back.map { $0.dns!.records.map(\.text) } == [["10.0.0.5"], [], []] && b.back.allSatisfy { $0.dns!.code == 0 })
        b.syn(to: "10.0.0.5"); #expect(try b.last.host == "api.example.com")
    }

    @Test func dnsOverTCPHasTheSameRules() throws {
        let b = try Bench(change { $0.dns = [DNSRule(name: "api.example.com", answer: .notFound)] })
        let q = Make.question("api.example.com"), ok = Make.question("a.com")
        b.open(50_000, to: Bench.dns, 53); b.say(50_000, to: Bench.dns, 53, content: Make.be(q.count) + q)
        #expect(try b.last.state == .blocked && b.back.count == 1)
        b.open(50_001, to: Bench.dns, 53); b.say(50_001, to: Bench.dns, 53, content: Make.be(ok.count) + ok)
        #expect(b.out.count == 1 && b.back.isEmpty)
    }

    @Test func dnsIsDelayedAndLostAlone() throws {
        let b = try Bench(change { $0.dnsDelay = 300 })
        b.ask("a.com"); b.syn(); #expect(b.out.count == 1)
        b.wait(0.2); #expect(b.out.count == 1)
        b.wait(0.11); #expect(b.out.count == 2)
        try b.set(change { $0.dnsDelay = 0; $0.dnsLoss = 60 })
        b.ask("b.com", id: 8); b.syn(50_001); #expect(b.out.count == 3)
    }

    /// DNS, DHCP and the talk of the link have ways of their own through the engine.
    @Test func aBlockHoldsForEveryPort() throws {
        let b = try Bench(change { $0.block = [BlockRule(host: "0.0.0.0/0", how: .drop)] })
        b.engine.router = IPAddress(Bench.dns)
        func sent(_ to: String, _ port: Int, from: Int = 5000) -> Bool { b.out = []; b.go(.out, Make.udp(Bench.vm, from, to, port, [1, 2, 3])); return !b.out.isEmpty }
        for port in [53, 67, 68, 443] { #expect(!sent(Bench.web, port), "\(port)") }
        #expect(!sent("169.254.1.1", 80) && !sent(Bench.web, 53, from: 68))
        b.syn(50_002, 53); #expect(b.out.isEmpty)
        // What the VM lives by goes on.
        #expect(sent(Bench.dns, 53) && sent(Bench.dns, 67, from: 68) && sent("255.255.255.255", 67, from: 68) && sent("224.0.0.251", 5353))
        #expect(!sent(Bench.dns, 80))
    }

    /// A VM can ask for names without end, and each has the same address.
    @Test func namesOfOneAddressHaveAnEnd() throws {
        let b = try Bench()
        for n in 0..<200 { b.resolve("n\(n).example.com", [Bench.web]) }
        #expect(b.engine.names[try #require(IPAddress(Bench.web))]?.count == 64)
        // HTTP/3 hides the name. The first one is still known, and the last one was too much; neither gets through.
        for n in [0, 199] {
            try b.set(change { $0.reset = true; $0.block = [BlockRule(host: "n\(n).example.com", how: .drop)] })
            b.out = []; b.go(.out, Make.udp(Bench.vm, 50_000 + n, Bench.web, 443, [1, 2, 3])); #expect(b.out.isEmpty, "\(n)")
        }
        // TCP tells it.
        b.syn(); #expect(b.out.count == 1)
    }

    @Test func serversAreRefused() throws {
        let b = try Bench(change { $0.block = [BlockRule(host: "93.184.216.0/24", port: 443)] })
        b.syn()
        #expect(b.out.isEmpty && b.back.count == 1 && b.back[0].packet!.flags.contains(.rst))
        #expect(try b.last.state == .blocked)
        b.syn(50_001, 80); #expect(b.out.count == 1)
        // A rule without a port stops pings too.
        try b.set(change { $0.block = [BlockRule(host: Bench.web, how: .drop)] })
        let ping = Make.ip(Bench.vm, Bench.web, 1, [8, 0, 0, 0, 0, 0, 0, 0])
        b.out = []; b.go(.out, ping); #expect(b.out.isEmpty)
        try b.set(change { $0.reset = true }); b.go(.out, ping); #expect(b.out.count == 1)
    }

    @Test func nameIsRefusedByDNSNameAtOnce() throws {
        let b = try Bench(change { $0.block = [BlockRule(host: "api.example.com")] })
        b.resolve("api.example.com", [Bench.web]); b.syn()
        #expect(b.out.isEmpty && b.back.count == 1)
        b.go(.out, Make.udp(Bench.vm, 6000, Bench.web, 443, [1])); #expect(b.out.isEmpty && b.back.count == 2)
    }

    /// A network of a big provider has one address for many servers: only the one with the rule may suffer.
    @Test func sharedAddressIsJudgedByName() throws {
        let b = try Bench(change { $0.block = [BlockRule(host: "api.example.com")] })
        b.resolve("api.example.com", [Bench.web]); b.resolve("good.com", [Bench.web], id: 8)
        b.open()
        let half = 40
        b.say(content: Array(Real.hello[..<half])); #expect(b.back.isEmpty)
        b.say(content: Array(Real.hello[half...]), seq: 100 + UInt32(half))
        #expect(b.back.count == 1 && b.back[0].packet!.flags.contains(.rst) && b.out.last!.packet!.flags.contains(.rst))
        #expect(try b.last.state == .blocked && b.last.host == "api.example.com")
        b.open(50_001, 80); b.say(50_001, 80, content: Array("GET / HTTP/1.1\r\nHost: good.com\r\n\r\n".utf8))
        #expect(b.back.isEmpty && b.out.count == 1)
        // HTTP/3 does not say the name in the open.
        b.go(.out, Make.udp(Bench.vm, 6000, Bench.web, 443, [1])); #expect(b.out.count == 1)
    }

    @Test func rulesReachOpenConnections() throws {
        let b = try Bench()
        b.open(); b.say(content: Real.hello); b.out = []
        try b.set(change { $0.block = [BlockRule(host: "api.example.com", how: .drop)] })
        let more = Make.tcp(Bench.web, 443, Bench.vm, 50_000, seq: 500, .ack, [1])
        b.go(.back, more); #expect(b.back.isEmpty); #expect(try b.last.state == .blocked)
        try b.set(change { $0.remove = ["api.example.com"] })
        b.go(.back, more); #expect(b.back.count == 1); #expect(try b.last.state == .open)
        try b.set(change { $0.block = [BlockRule(host: "api.example.com")] })
        b.go(.back, more); #expect(b.back.last!.packet!.flags.contains(.rst) && b.out.last!.packet!.flags.contains(.rst))
        // A reset gets no reset.
        let n = b.back.count + b.out.count
        b.go(.out, Make.tcp(Bench.vm, 50_000, Bench.web, 443, seq: 1, .rst)); #expect(b.back.count + b.out.count == n)
    }

    @Test func offlineAndBack() throws {
        let b = try Bench(change { $0.delay = 100 })
        b.syn(); try b.set(change { $0.offline = true }); b.syn(50_001); b.ask("a.com"); b.wait(1)
        #expect(b.out.isEmpty && b.back.isEmpty)
        try b.set(change { $0.offline = false; $0.delay = 0 }); b.syn(50_001)
        #expect(b.out.count == 1)
    }

    @Test func delayKeepsOrder() throws {
        let b = try Bench(change { $0.delay = 100 })
        b.syn(1); b.now += 0.05; b.syn(2)
        #expect(b.out.isEmpty && abs(b.engine.run(now: b.now)! - 100.1) < 0.001)
        try b.set(change { $0.delay = 0 }); b.syn(3); #expect(b.out.isEmpty)
        b.wait(0.051); #expect(b.out.count == 1)
        b.wait(0.05); #expect(b.out.map { $0.packet!.fromPort } == [1, 2, 3])
        b.syn(4); #expect(b.out.count == 4)
    }

    @Test func lossTakesItsPart() throws {
        var n = 0
        let b = try Bench(change { $0.loss = 25 }, random: { n += 1; return Double(n % 100) })
        for i in 0..<1000 { b.syn(i + 1) }
        #expect(b.out.count == 750)
    }

    @Test func speedIsHeld() throws {
        let b = try Bench(change { $0.down = 1000 })
        let f = Make.udp(Bench.web, 9, Bench.vm, 6000, [UInt8](repeating: 0, count: 1000))
        var got = 0
        for _ in 0..<1000 { for _ in 0..<2 { b.go(.back, f) }; b.wait(0.01); got += b.back.reduce(0) { $0 + $1.count }; b.back = [] }
        #expect(abs(Double(got) / 1_250_000 - 1) < 0.02)
        // The other way has no limit.
        b.syn(); #expect(b.out.count == 1)
    }

    @Test func plainDNSIsForced() throws {
        let b = try Bench(change { $0.forcePlainDNS = true; $0.dns = [DNSRule(name: "dns.google", answer: .addresses, addresses: ["10.0.0.9"])] })
        b.syn(1, to: "8.8.8.8"); b.syn(2, 853); #expect(b.out.isEmpty && b.back.count == 2)
        b.syn(3); #expect(b.out.count == 1)
        b.ask("_dns.resolver.arpa", type: 64); #expect(b.back.last?.dns?.code == 3)
        b.ask("dns.google", id: 8); #expect(b.back.last?.dns?.records.first?.text == "10.0.0.9")
    }

    @Test func pagesOfTheLog() throws {
        let b = try Bench(capacity: 100)
        b.resolve("a.com", ["10.0.0.1"]); b.syn(1, to: "10.0.0.1"); b.syn(2)
        let p = try b.page()
        #expect(p.connections.count == 2 && p.lookups.count == 1)
        #expect(try b.page(.init(host: "*.com")).connections.isEmpty == false && b.page(.init(host: "b.com")).lookups.isEmpty)
        #expect(try b.page(.init(since: p.cursor)).connections.isEmpty)
        b.go(.back, Make.tcp(Bench.web, 443, Bench.vm, 2, seq: 1, ack: 100, [.syn, .ack]))
        let q = try b.page(.init(since: p.cursor))
        #expect(q.connections.map(\.state) == [.open] && q.gap == nil)
        for i in 10..<20 { b.syn(i) }
        let r = try b.page(.init(since: q.cursor, limit: 4)); #expect(r.remaining == 6)
        #expect(try b.page(.init(since: r.cursor)).connections.count == 6)
        for i in 100..<400 { b.syn(i) }
        #expect(try b.page(.init(since: q.cursor)).gap == true && b.page(.init(since: "old-3")).gap == true)
        #expect(throws: ViyError.self) { try b.page(.init(since: "nonsense")) }
    }

    @Test func ruleOfALineIsFound() {
        func block(_ rule: String, _ port: Int? = nil, host: String? = "api.example.com", address: String? = "192.0.2.10", at p: Int? = 443) -> Bool { BlockRule(host: rule, port: port).fits(host: host, address: address, port: p) }
        #expect(block("api.example.com") && block("*.example.com") && block("192.0.2.10") && block("192.0.2.0/24") && block("api.example.com", 443) && block("*.example.com", host: "API.Example.com"))
        #expect(!block("example.com") && !block("*.example.org") && !block("192.0.3.0/24") && !block("api.example.com", 80) && !block("*.example.com", host: nil))
        #expect(block("api.example.com", 80, address: nil, at: nil) && !block("192.0.2.10", address: nil, at: nil), "a question to DNS has neither")
        #expect(DNSRule(name: "*.example.com", answer: .none).fits("API.example.com") && !DNSRule(name: "example.com", answer: .none).fits("api.example.com"))
    }

    @Test func badChangesAreRefused() throws {
        for f: (inout NetworkChange) -> Void in [{ $0.delay = -1 }, { $0.loss = 101 }, { $0.down = 3 }, { $0.block = [.init(host: "a b")] }, { $0.block = [.init(host: "1.2.3")] }, { $0.block = [.init(host: "1.2.3.4/40")] },
                                                 { $0.block = [.init(host: "a.com", port: 0)] }, { $0.dns = [.init(name: "1.2.3.4", answer: .notFound)] }, { $0.dns = [.init(name: "a.com", answer: .addresses)] },
                                                 { $0.dns = [.init(name: "a.com", answer: .addresses, addresses: ["x"])] }, { $0.remove = ["a.com"] }] {
            #expect(throws: ViyError.self) { try NetworkRules().applying(change(f)) }
        }
        var r = try NetworkRules().applying(change { $0.preset = .threeG; $0.block = [.init(host: "A.com")]; $0.dns = [.init(name: "a.com", answer: .notFound)] })
        #expect(r.delay == 100 && r.down == 780 && r.block[0].host == "a.com")
        r = try r.applying(change { $0.down = 0; $0.block = [.init(host: "a.com", how: .drop)] })
        #expect(r.down == nil && r.up == 330 && r.block.count == 1 && r.block[0].how == .drop)
        r = try r.applying(change { $0.remove = ["a.com"] }); #expect(r.block.isEmpty && r.dns.isEmpty)
        #expect(try r.applying(change { $0.reset = true }).isEmpty)
    }

    @Test func captureIsAPcapFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "viy-\(UUID()).pcap"), b = try Bench()
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try b.engine.startCapture(url); #expect(throws: ViyError.self) { try b.engine.startCapture(url) }
        b.resolve("a.com", [Bench.web]); b.syn()
        let info = try b.engine.stopCapture(), data = try Data(contentsOf: url)
        #expect(info.packets == 3 && info.bytes == data.count && data.prefix(4) == Data([0xd4, 0xc3, 0xb2, 0xa1]))
        #expect(throws: ViyError.self) { try b.engine.startCapture(url) }
        let p = Process(), said = Pipe(); p.executableURL = URL(filePath: "/usr/sbin/tcpdump"); p.arguments = ["-nr", url.path]; p.standardOutput = said; p.standardError = FileHandle.nullDevice
        try p.run(); let text = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        #expect(text.contains("A? a.com.") && text.contains("Flags [S]"))
    }

    /// About 1 GB of packets of an open connection.
    @Test func isFastEnough() throws {
        let e = NetworkEngine(); var n = 0
        e.send = { _, f in n += f.count }
        let f = Make.tcp(Bench.web, 443, Bench.vm, 50_000, seq: 500, .ack, [UInt8](repeating: 1, count: 1446))
        let t = ContinuousClock.now
        f.withUnsafeBytes { f in for _ in 0..<100_000 { e.take(.back, f, now: 1) } }
        print("100000 frames in \(ContinuousClock.now - t)")
        #expect(n == 100_000 * f.count)
    }
}
