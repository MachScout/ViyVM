import Foundation
import ViyProtocol

public enum Way: Sendable { case out, back }

/// Decides about every frame between the VM and the network. It has no sockets and no clock of its own, and is used from one queue only.
public final class NetworkEngine {
    /// Where frames go: `out` to the network, `back` to the VM.
    public var send: (Way, UnsafeRawBufferPointer) -> Void = { _, _ in }
    public private(set) var rules = NetworkRules()
    public private(set) var overflow = 0
    /// Gives the VM its address and answers its DNS. A block of a whole network does not take these away.
    public var router: IPAddress?
    /// New connections whose application is not known yet.
    public private(set) var unowned: [(id: Int, port: PortOwner.Port)] = []

    private var compiled = Compiled(NetworkRules())
    private var flows: [Flow.Key: Flow] = [:]
    private let log: NetworkLog
    private struct Question: Hashable { var port: Int, id: UInt16, server: IPAddress }
    private var questions: [Question: Lookup] = [:]
    /// Names that DNS gave for an address.
    private(set) var names: [IPAddress: Set<String>] = [:]
    /// The VM can ask for any number of names, so there is an end to what is remembered: for one address or name, and in all.
    private static let mostNames = 64, mostAtAll = 100_000
    private var nameCount = 0, aliasCount = 0
    /// Names that another name led to. macOS remembers the first step and later asks only about the last one.
    private var aliases: [String: Set<String>] = [:]
    private var lines: [Way: Line] = [.out: Line(), .back: Line()]
    private let random: () -> Double
    private var capture: Capture?

    public init(capacity: Int = 5000, run: String = String(UInt64(Date().timeIntervalSince1970 * 1000), radix: 36), random: @escaping () -> Double = { .random(in: 0..<100) }) {
        log = NetworkLog(capacity: capacity, run: run); self.random = random
    }

    // MARK: Asking and telling

    public func set(_ r: NetworkRules) {
        rules = r; compiled = Compiled(r)
        // What is under way has left the cable too.
        if r.offline { for w in [Way.out, .back] { lines[w] = Line() } }
        for f in flows.values {
            let old = f.verdict
            f.verdict = verdict(f)
            // The VM still tries what was dropped in silence, so it goes on. What was refused is over.
            if old == .drop, f.verdict == nil, f.record.state == .blocked { f.end = nil; f.record.state = f.nextIn == nil ? .connecting : .open; log.touch(f) }
        }
    }
    public func page(_ r: NetworkLogRequest, now: Double) throws -> NetworkLogPage { log.sweep(now); return try log.page(r, now: now) }
    public var cursor: String { log.cursor }
    public func status(now: Double) -> NetworkStatus {
        log.sweep(now)
        return NetworkStatus(rules: rules, open: log.flows.count { $0.record.state == .open }, lookups: log.lookupCount, capture: capture?.info, overflow: overflow)
    }
    /// The newest connection to a server that began or sent something after a cursor.
    public func connection(to host: String, since: String, _ fits: (NetworkConnection) -> Bool, now: Double = 0) throws -> NetworkConnection? {
        let h = try HostPattern(host), after = try log.position(since)
        return log.flows.last { $0.acted > after && ($0.record.host.map(h.fits) ?? false || h.fits($0.key.address)) && fits($0.record) }.map { NetworkLog.show($0, max(now, $0.last)) }
    }
    /// The newest question about a name after a cursor.
    public func lookup(to name: String, since: String) throws -> NetworkLookup? {
        let h = try HostPattern(name), after = try log.position(since)
        return log.lookups.last { $0.version > after && h.fits($0.record.name) }?.record
    }
    /// Counts a frame that a socket did not take.
    public func lost() { overflow += 1 }

    public func takeUnowned() -> [(id: Int, port: PortOwner.Port)] { defer { unowned = [] }; return unowned }
    public func own(_ id: Int, _ app: AppInfo) {
        guard let f = log.flows.last(where: { $0.record.id == id }), f.record.app == nil else { return }
        f.record.app = app; log.touch(f)
    }

    public func startCapture(_ file: URL, limit: Int = 1 << 30) throws -> NetworkCapture {
        guard capture == nil else { throw ViyError(.badRequest, "Packets are being recorded already.", hint: "End it first with: viy net capture stop") }
        let c = try Capture(file, limit: limit); capture = c; return c.info
    }
    public func stopCapture() throws -> NetworkCapture {
        guard let c = capture else { throw ViyError(.badRequest, "No packets are being recorded.") }
        capture = nil; return c.close()
    }

    // MARK: Frames

    public func take(_ way: Way, _ f: UnsafeRawBufferPointer, now: Double) {
        guard f.count >= Packet.link else { return }
        if way == .out { capture?.write(f) }
        if rules.offline { return }
        guard let p = Packet(f) else {
            // Pings and pieces of split packets have no port, but an address.
            if let (from, to) = Packet.ends(f), compiled.block.contains(where: { $0.port == nil && $0.host.fits(way == .out ? to : from) }) { return }
            return put(way, f, now)
        }
        let port = way == .out ? p.toPort : p.fromPort
        // DNS, DHCP and the talk of the link go ways of their own, and a block of an address holds for them too.
        if isBlocked(way, p, port), !(way == .out && port == 53 && hasRule(p, f)) { return p.proto == .tcp ? tcp(way, p, f, now) : udp(way, p, f, now) }
        if p.proto == .udp, port == 53 { return way == .out ? ask(p, f, now) : answered(p, f, now) }
        if p.from.isLocalTalk || p.to.isLocalTalk || p.proto == .udp && [67, 68, 546, 547].contains(port) { return put(way, f, now) }
        p.proto == .tcp ? tcp(way, p, f, now) : udp(way, p, f, now)
    }

    private func isBlocked(_ way: Way, _ p: Packet, _ port: Int) -> Bool {
        guard !compiled.block.isEmpty else { return false }
        let far = way == .out ? p.to : p.from
        return !far.isGroup && !(far == router && p.proto == .udp && [53, 67].contains(port)) && compiled.block.contains { !$0.host.isName && ($0.port == nil || $0.port == port) && $0.host.fits(far) }
    }
    /// A question that is answered here goes to no server.
    private func hasRule(_ p: Packet, _ f: UnsafeRawBufferPointer) -> Bool {
        guard p.proto == .udp, let q = DNSMessage(UnsafeRawBufferPointer(rebasing: f[p.payload])), !q.isAnswer else { return false }
        return rule(q.name) != nil
    }

    private func flow(_ way: Way, _ p: Packet, _ now: Double, _ state: NetworkConnection.State) -> Flow {
        let key = Self.key(way, p)
        let known = names[key.address]
        let f = Flow(key, NetworkConnection(id: log.nextID(), proto: p.proto == .tcp ? "tcp" : "udp", host: known?.count == 1 ? known!.first : nil,
                                            address: key.address.description, port: key.remotePort, began: Date(), state: state), now: now)
        for old in log.add(f) where flows[old.key] === old { flows[old.key] = nil }
        flows[key] = f; f.verdict = verdict(f); f.acted = f.version
        unowned.append((f.record.id, .init(proto: f.record.proto, port: key.port)))
        // Nobody asks when the guest tools are old.
        if unowned.count > 1000 { unowned.removeFirst(500) }
        return f
    }
    private static func key(_ way: Way, _ p: Packet) -> Flow.Key {
        way == .out ? .init(proto: p.proto, port: p.fromPort, address: p.to, remotePort: p.toPort) : .init(proto: p.proto, port: p.toPort, address: p.from, remotePort: p.fromPort)
    }

    private func verdict(_ f: Flow) -> BlockRule.How? {
        let known = f.named ? f.record.host.map { [$0] } ?? [] : names[f.key.address] ?? []
        for b in compiled.block where b.port == nil || b.port == f.key.remotePort {
            if !b.host.isName { if b.host.fits(f.key.address) { return b.how }; continue }
            // An address with several names is judged later, by the name in the connection. HTTP/3 hides it, so
            // that is closed when in doubt: applications then take TCP.
            let hidden = f.key.proto == .udp && f.key.remotePort == 443
            if hidden ? known.isEmpty || known.count >= Self.mostNames || known.contains(where: b.host.fits) : !known.isEmpty && known.allSatisfy(b.host.fits) { return b.how }
        }
        return nil
    }

    private func tcp(_ way: Way, _ p: Packet, _ f: UnsafeRawBufferPointer, _ now: Double) {
        let key = Self.key(way, p), first = way == .out && p.flags.contains(.syn) && !p.flags.contains(.ack)
        var flow = flows[key]
        // The port is used again.
        if first, let old = flow, old.nextOut != p.seq &+ 1 { end(old, .closed, now); flow = nil }
        if flow == nil {
            // One that began before this process did, or one that is over.
            guard first || !p.flags.contains(.rst) && !p.flags.contains(.fin) && !p.flags.contains(.syn) else { return put(way, f, now) }
            flow = self.flow(way, p, now, first ? .connecting : .open)
            if !first { flow!.greeting = nil }
        }
        let c = flow!
        c.last = now

        let start = p.seq &+ (p.flags.contains(.syn) ? 1 : 0), after = start &+ UInt32(p.payload.count), last = after &+ (p.flags.contains(.fin) ? 1 : 0)
        let expected = way == .out ? c.nextOut : c.nextIn
        // A reset carries nothing, and its number may be 0: so macOS 27 in the VM answers the reset of a server.
        let new = p.flags.contains(.rst) ? 0 : expected.map { Int(Int32(bitPattern: after &- $0)) } ?? p.payload.count
        if way == .out, new > 0, new == p.payload.count, c.greeting != nil { greet(c, f[p.payload]) }

        if let how = c.verdict {
            if !c.ended { end(c, .blocked, now) }
            if way == .out, c.nextOut == nil { c.nextOut = after }
            // A reset is never answered with another one.
            guard how == .refuse, !p.flags.contains(.rst) else { return }
            put(way == .out ? .back : .out, p.resetBack(f), now)
            if !first { put(way, p.resetOn(f), now) }
            return
        }
        if new > 0 { if way == .out { c.record.sent += new } else { c.record.received += new }; log.touch(c); if way == .out { c.acted = c.version } }
        if expected == nil || new > 0 || new == 0 && last != after { if way == .out { c.nextOut = last } else { c.nextIn = last } }

        if p.flags.contains(.rst) {
            if !c.ended { end(c, c.record.state == .connecting ? .refused : c.finOut || c.finIn ? .closed : .reset, now) }
        } else {
            if way == .back, p.flags.contains(.syn), c.record.state == .connecting { c.record.state = .open; c.record.connect = Self.ms(now - c.start); log.touch(c) }
            if p.flags.contains(.fin) { if way == .out { c.finOut = true } else { c.finIn = true } }
            if c.finOut, c.finIn, !c.ended { end(c, .closed, now) }
        }
        put(way, f, now)
    }

    /// Looks for the name of the server in what the VM says first.
    private func greet(_ c: Flow, _ part: Slice<UnsafeRawBufferPointer>) {
        c.greeting! += part
        if c.key.remotePort == 53 {
            // DNS over TCP is for long answers. A name with a rule never has one, so nobody needs to ask for it here.
            let m = c.greeting!
            guard m.count > 2, m.count >= 2 + (Int(m[0]) << 8 | Int(m[1])) else { return }
            if let q = m.withUnsafeBytes({ DNSMessage(UnsafeRawBufferPointer(rebasing: $0[2...])) }), rule(q.name) != nil { c.verdict = .refuse }
            c.greeting = nil; return
        }
        switch Greeting.read(c.greeting!) {
        case .more: if c.greeting!.count > 65_000 { c.greeting = nil }
        case .none: c.greeting = nil
        case .name(let n): c.greeting = nil; c.named = true; c.record.host = n; c.verdict = verdict(c); log.touch(c); c.acted = c.version
        }
    }

    private func end(_ c: Flow, _ state: NetworkConnection.State, _ now: Double) {
        if !c.ended { c.record.state = state; c.end = now; log.touch(c) }
        c.greeting = nil
    }

    private func udp(_ way: Way, _ p: Packet, _ f: UnsafeRawBufferPointer, _ now: Double) {
        var flow = flows[Self.key(way, p)]
        if let old = flow, old.ended && old.verdict == nil || now - old.last > 30 { end(old, .closed, now); flow = nil }
        let c = flow ?? self.flow(way, p, now, way == .out ? .connecting : .open)
        c.last = now
        if let how = c.verdict {
            if !c.ended { end(c, .blocked, now) }
            if how == .refuse, way == .out { put(.back, p.unreachableBack(f), now) }
            return
        }
        if way == .out { c.record.sent += p.payload.count } else {
            c.record.received += p.payload.count
            if c.record.state == .connecting { c.record.state = .open; c.record.connect = Self.ms(now - c.start) }
        }
        log.touch(c); if way == .out { c.acted = c.version }
        put(way, f, now)
    }

    // MARK: DNS

    private func rule(_ name: String) -> Compiled.Answer? {
        compiled.dns.first { r in r.name.fits(name) } ?? aliases[name].flatMap { all in compiled.dns.first { r in all.allSatisfy(r.name.fits) } }
    }

    private func ask(_ p: Packet, _ f: UnsafeRawBufferPointer, _ now: Double) {
        let m = UnsafeRawBufferPointer(rebasing: f[p.payload])
        guard let q = DNSMessage(m), !q.isAnswer else { return put(.out, f, now) }
        let key = Question(port: p.fromPort, id: q.id, server: p.to)
        // The same question again belongs to the first.
        let l: Lookup
        if let old = questions[key], old.record.name == q.name, now - old.start < 30, old.record.result == "waiting" || old.record.result == "no_answer" { l = old } else {
            l = Lookup(NetworkLookup(id: log.nextID(), name: q.name, type: DNSMessage.typeName(q.type), began: Date()), now: now)
            log.add(l)
            if questions.count > 2000 { questions = questions.filter { now - $0.value.start < 30 } }
            questions[key] = l
        }
        func lose() -> Bool { rules.dnsLoss > 0 && random() < rules.dnsLoss }
        guard let r = rule(q.name) else { if !lose() { put(.out, f, now, more: rules.dnsDelay) }; return }

        l.record.byRule = true; log.touch(l)
        if r.answer == .none || lose() { return }
        let code = switch r.answer { case .notFound: 3; case .refused: 5; default: 0 }
        let fit = r.addresses.filter { q.type == ($0.isV6 ? 28 : 1) }
        l.record.result = Self.result(code); l.record.answers = fit.map(\.description); l.record.took = Self.ms(now - l.start) + rules.dnsDelay + 2 * rules.delay
        for a in fit { name(a, q.name) }
        questions[key] = nil
        // Both ways of the delay, because the question goes nowhere.
        put(.back, p.udpBack(f, q.answer(m, code: code, addresses: fit)), now, more: rules.dnsDelay + rules.delay)
    }

    private func answered(_ p: Packet, _ f: UnsafeRawBufferPointer, _ now: Double) {
        if let a = DNSMessage(UnsafeRawBufferPointer(rebasing: f[p.payload])), a.isAnswer, let l = questions.removeValue(forKey: .init(port: p.toPort, id: a.id, server: p.from)), l.record.name == a.name {
            l.record.result = Self.result(a.code); l.record.took = Self.ms(now - l.start); l.record.answers = a.records.filter { $0.type == a.type || $0.type == 5 }.map(\.text)
            for r in a.records where r.type == 5 && r.text != a.name {
                if aliases.count > 20_000 || aliasCount > Self.mostAtAll { aliases = [:]; aliasCount = 0 }
                Self.keep(aliases[a.name] ?? [a.name], in: &aliases[r.text, default: []], &aliasCount)
            }
            for r in a.records { for address in r.addresses { name(address, a.name) } }
            log.touch(l)
        }
        put(.back, f, now)
    }

    private func name(_ a: IPAddress, _ n: String) {
        if names.count > 20_000 || nameCount > Self.mostAtAll { names = [:]; nameCount = 0 }
        Self.keep(aliases[n] ?? [n], in: &names[a, default: []], &nameCount)
        for f in flows.values where f.key.address == a && !f.named { f.verdict = verdict(f) }
    }
    /// A full set takes no more, and `verdict` counts it as in doubt. If old names went instead, the VM could make a blocked one be forgotten.
    private static func keep(_ new: Set<String>, in all: inout Set<String>, _ count: inout Int) {
        let more = new.subtracting(all).prefix(max(0, mostNames - all.count))
        all.formUnion(more); count += more.count
    }
    private static func result(_ code: Int) -> String { switch code { case 0: "ok"; case 3: "not_found"; case 5: "refused"; default: "failed" } }
    private static func ms(_ s: Double) -> Double { (s * 10_000).rounded() / 10 }

    // MARK: The line: delay, loss, speed

    private struct Line {
        var waiting: [(at: Double, frame: [UInt8])] = [], first = 0, bytes = 0
        /// When the frames so far have gone through the limit of speed.
        var free = 0.0
        /// Questions to DNS that wait longer than the rest.
        var aside: [(at: Double, frame: [UInt8])] = []
        var isFree: Bool { first == waiting.count }
    }
    private static let most = 64 << 20

    private func put(_ way: Way, _ frame: [UInt8], _ now: Double, more: Double = 0) { frame.withUnsafeBytes { put(way, $0, now, more: more) } }
    private func put(_ way: Way, _ f: UnsafeRawBufferPointer, _ now: Double, more: Double = 0) {
        if rules.loss > 0, random() < rules.loss { return }
        let speed = way == .out ? rules.up : rules.down
        if speed == nil, rules.delay == 0, more == 0, lines[way]!.isFree { return deliver(way, f) }
        var at = now
        if let speed {
            let rate = Double(speed) * 125, wait = max(0, lines[way]!.free - now)
            // As in a router: what does not fit into its memory is lost. TCP learns the speed from that.
            guard wait * rate <= max(50 * 1514, rate / 2) else { return }
            at = now + wait + Double(f.count) / rate
            lines[way]!.free = at
        }
        at += (rules.delay + more) / 1000
        if more > 0 {
            let i = lines[way]!.aside.lastIndex { $0.at <= at }.map { $0 + 1 } ?? 0
            lines[way]!.aside.insert((at, Array(f)), at: i); return
        }
        guard lines[way]!.bytes + f.count <= Self.most else { overflow += 1; return }
        // A shorter delay must not let later frames overtake.
        lines[way]!.waiting.append((max(at, lines[way]!.waiting.last?.at ?? 0), Array(f))); lines[way]!.bytes += f.count
    }

    /// Sends what has waited long enough. Answers when to come again.
    public func run(now: Double) -> Double? {
        for way in [Way.out, .back] {
            while let x = lines[way]!.aside.first, x.at <= now { lines[way]!.aside.removeFirst(); x.frame.withUnsafeBytes { deliver(way, $0) } }
            while lines[way]!.first < lines[way]!.waiting.count, case let x = lines[way]!.waiting[lines[way]!.first], x.at <= now {
                lines[way]!.first += 1; lines[way]!.bytes -= x.frame.count
                x.frame.withUnsafeBytes { deliver(way, $0) }
            }
            // Cut in blocks: from the front of a long list it would cost much.
            if lines[way]!.first == lines[way]!.waiting.count || lines[way]!.first > 1024 { lines[way]!.waiting.removeFirst(lines[way]!.first); lines[way]!.first = 0 }
        }
        return lines.values.flatMap { l in [l.aside.first?.at, l.first < l.waiting.count ? l.waiting[l.first].at : nil] }.compactMap { $0 }.min()
    }

    private func deliver(_ way: Way, _ f: UnsafeRawBufferPointer) {
        if way == .back { capture?.write(f) }
        send(way, f)
    }
}
