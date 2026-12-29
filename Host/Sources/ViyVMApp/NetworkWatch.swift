import Foundation
import Observation
import ViyCore
import ViyNetwork
import ViyProtocol

/// A line of the list: a connection, or a question to DNS.
struct NetworkLine: Identifiable, Equatable, Sendable {
    enum State: CaseIterable, Sendable {
        case connecting, open, closed, refused, reset, noAnswer, blocked, waiting, found, notFound, failed

        var words: String {
            switch self {
            case .connecting: tr("Connecting…")
            case .open: tr("Open")
            case .closed: tr("Closed")
            case .refused: tr("Refused")
            case .reset: tr("Broken off")
            case .noAnswer: tr("No answer")
            case .blocked: tr("Blocked")
            case .waiting: tr("Waiting…")
            case .found: tr("Found")
            case .notFound: tr("Not found")
            case .failed: tr("Failed")
            }
        }
    }

    let id: Int
    let began: Date
    let isLookup: Bool
    /// `TCP`, `UDP`, `DNS A`.
    let type: String
    /// The log does not know who asked DNS. For a connection nil means that the guest tools could not tell.
    let app: String?
    /// The name of the server, if it is known, or the name that was asked for.
    let host: String?
    /// For a question what it was answered with.
    let address: String
    let port: Int?
    let state: State
    /// A rule did it, not the server.
    let byRule: Bool
    let sent, received: Int?
    /// Milliseconds until the answer.
    let took: Double?
    private let searched: String

    init(_ c: NetworkConnection) {
        id = c.id; began = c.began; isLookup = false; type = c.proto.uppercased(); app = c.app?.name; host = c.host; address = c.address; port = c.port
        state = switch c.state { case .connecting: .connecting; case .open: .open; case .closed: .closed; case .refused: .refused; case .reset: .reset; case .noAnswer: .noAnswer; case .blocked: .blocked }
        byRule = c.state == .blocked; sent = c.sent; received = c.received; took = c.connect
        searched = Self.key([c.host, c.app?.name, Self.place(c.address, c.port), type])
    }
    init(_ l: NetworkLookup) {
        id = l.id; began = l.began; isLookup = true; type = "DNS \(l.type)"; app = nil; host = l.name; address = l.told.joined(separator: ", "); port = nil
        state = switch l.result { case "ok": .found; case "not_found": .notFound; case "refused": .refused; case "no_answer": .noAnswer; case "waiting": .waiting; default: .failed }
        byRule = l.byRule; sent = nil; received = nil; took = l.took
        searched = Self.key([l.name, l.told.joined(separator: " "), type])
    }

    /// Whom a rule made from this line would be about.
    var target: String { host ?? address }
    var place: String { Self.place(address, port) }
    private static func place(_ address: String, _ port: Int?) -> String { port.map { address.contains(":") ? "[\(address)]:\($0)" : "\(address):\($0)" } ?? address }
    private static func key(_ parts: [String?]) -> String { parts.compactMap { $0 }.joined(separator: "\n").lowercased() }

    /// Those with a text in the name, the application, the address, the type or the state. Of a kind when one is given.
    static func filter(_ all: [NetworkLine], _ kind: NetworkLogRequest.Kind?, _ text: String) -> [NetworkLine] {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        if text.isEmpty, kind == nil { return all }
        // The words of a state depend on the language, so they are looked at once here and not kept in every line.
        let states = Set(State.allCases.filter { $0.words.lowercased().contains(text) })
        return all.filter { l in (kind == nil || (kind == .lookups) == l.isLookup) && (text.isEmpty || states.contains(l.state) || l.searched.contains(text)) }
    }
}

/// The lines in the order in which things began, put together from pages of the log.
struct NetworkLines: Equatable, Sendable {
    /// More would make every change of the table slow.
    static let most = 5000
    private(set) var all: [NetworkLine] = []
    /// Up to where the log was read. Before the dash it names the run of the VM; no run is called "0", so all of the log counts as new at first.
    private(set) var cursor = "0-0"
    /// The newest line that had to go. What happens later in those connections does not bring them back.
    private var dropped = 0

    init(_ pages: NetworkLogPage...) { pages.forEach { add($0) } }

    mutating func add(_ p: NetworkLogPage, most: Int = Self.most) {
        if p.cursor.prefix(while: { $0 != "-" }) != cursor.prefix(while: { $0 != "-" }) { all = []; dropped = 0 }
        cursor = p.cursor
        var new = Dictionary((p.connections.map(NetworkLine.init) + p.lookups.map(NetworkLine.init)).filter { $0.id > dropped }.map { ($0.id, $0) }) { _, b in b }
        guard !new.isEmpty else { return }
        for i in all.indices { if let n = new.removeValue(forKey: all[i].id) { all[i] = n } }
        // An old connection comes back after Clear when something happens in it.
        all = (all + new.values).sorted { $0.id < $1.id }
        if all.count > most { dropped = all[all.count - most - 1].id; all.removeFirst(all.count - most) }
    }
    mutating func clear() { all = [] }
}

extension BlockRule {
    var words: String { port.map { "\(host):\($0)" } ?? host }
    func isSame(as r: BlockRule) -> Bool { host == r.host && port == r.port }
}

/// The runner takes rules back by the host, with all of its ports and its answer of DNS, and puts new ones at the end. These changes touch
/// one rule and leave the others in their order: the first one that fits wins.
extension NetworkRules {
    func replacing(_ old: BlockRule, with new: BlockRule? = nil) -> NetworkChange {
        guard block.contains(old) else { var c = NetworkChange(); c.block = new.map { [$0] }; return c }
        return change(block: block.compactMap { r in r == old ? new : new.map(r.isSame) == true ? nil : r }, dns: dns)
    }
    func replacing(_ old: DNSRule, with new: DNSRule? = nil) -> NetworkChange {
        guard dns.contains(old) else { var c = NetworkChange(); c.dns = new.map { [$0] }; return c }
        return change(block: block, dns: dns.compactMap { r in r == old ? new : r.name == new?.name ? nil : r })
    }

    private func change(block wanted: [BlockRule], dns wantedDNS: [DNSRule]) -> NetworkChange {
        let gone = Set(block.filter { r in !wanted.contains(where: r.isSame) }.map(\.host) + dns.filter { r in !wantedDNS.contains { $0.name == r.name } }.map(\.name))
        /// From the first one that would not be in its place.
        func again<R: Equatable>(_ left: [R], _ wanted: [R]) -> [R]? { let same = zip(left, wanted).prefix { $0 == $1 }.count; return same == wanted.count ? nil : Array(wanted[same...]) }
        var c = NetworkChange()
        c.remove = gone.isEmpty ? nil : gone.sorted()
        c.block = again(block.filter { !gone.contains($0.host) }, wanted); c.dns = again(dns.filter { !gone.contains($0.name) }, wantedDNS)
        return c
    }

    /// The rules that a new connection of a line would meet.
    func block(for l: NetworkLine) -> BlockRule? { block.first { $0.fits(host: l.host, address: l.isLookup ? nil : l.address, port: l.port) } }
    func answer(for l: NetworkLine) -> DNSRule? { l.host.flatMap { h in dns.first { $0.fits(h) } } }
    /// What the sheet opens with for a host: the rule that is there for just this one, else a new one.
    func blocking(_ host: String) -> NetworkWatch.Editing { block.first { $0.host == host.lowercased() && $0.port == nil }.map { .block($0, isNew: false) } ?? .block(BlockRule(host: host), isNew: true) }
    func answering(_ name: String) -> NetworkWatch.Editing { dns.first { $0.name == name.lowercased() }.map { .dns($0, isNew: false) } ?? .dns(DNSRule(name: name, answer: .notFound), isNew: true) }
}

/// The network of one VM as its window shows it: the log, the rules and the recording of packets.
@MainActor @Observable final class NetworkWatch {
    typealias Ask = @Sendable (_ method: String, _ params: JSONValue) async throws -> JSONValue
    /// What the folder of the VM says about it.
    struct Standing: Equatable, Sendable { var mode = NetworkMode.usual, runs = false }
    enum Phase: Equatable { case loading, on, withoutControl, off, gone }
    /// A rule in its sheet: one that is there already, or a new one with what is known of it.
    enum Editing: Identifiable, Equatable {
        case block(BlockRule, isNew: Bool), dns(DNSRule, isNew: Bool)
        var id: String { "\(self)" }
    }

    let name: String
    private(set) var phase = Phase.loading
    private(set) var mode = NetworkMode.usual
    private(set) var lines = NetworkLines()
    /// Only while it is on.
    private(set) var status: NetworkStatus?
    /// Why the last look failed, though the VM runs.
    private(set) var trouble: String?
    /// The last file that was finished.
    private(set) var recorded: NetworkCapture?
    var kind: NetworkLogRequest.Kind?
    var text = ""
    var editing: Editing?
    var problem: Machines.Problem?
    /// The person has scrolled up to read. What they read would move with every old line that is dropped, so those stay longer.
    @ObservationIgnored var isReading = false
    /// They move the list just now, and would feel a change of the table: it takes tens of milliseconds with many lines. What is new waits.
    @ObservationIgnored var isScrolling = false
    /// How many are on their way.
    private var changes = 0 { didSet { changed += 1 } }
    var isChanging: Bool { changes > 0 }

    @ObservationIgnored private let ask: Ask?
    @ObservationIgnored private let standing: @Sendable () async -> Standing?
    @ObservationIgnored private var last: Task<String?, Never>?
    /// Counts their beginnings and ends.
    @ObservationIgnored private var changed = 0

    init(_ name: String, ask: Ask? = nil, standing: (@Sendable () async -> Standing?)? = nil) {
        self.name = name
        self.ask = ask ?? { try await Machines.request(name, $0, $1) }
        self.standing = standing ?? {
            let home = Home.current()
            return try? await blocking { try Standing(mode: VMSettings(home.open(.vms, name)).network, runs: !home.state(name).state.isOff) }
        }
    }
    /// Made-up content, for drawing the window in tests. It asks nobody: the user may have a VM with that name.
    init(_ name: String, _ phase: Phase, mode: NetworkMode = .control, status: NetworkStatus? = nil, lines: NetworkLines = NetworkLines(), recorded: NetworkCapture? = nil) {
        self.name = name; ask = nil; standing = { nil }
        self.phase = phase; self.mode = mode; self.status = status; self.lines = lines; self.recorded = recorded
    }

    var shown: [NetworkLine] { NetworkLine.filter(lines.all, kind, text) }
    func clear() { lines.clear() }

    // MARK: Looking

    func run() async {
        while ask != nil, !Task.isCancelled { await look(); try? await Task.sleep(for: .seconds(1)) }
    }

    /// What is new in the log, then the rules.
    func look() async {
        do {
            var pages: [NetworkLogPage] = [], since = lines.cursor
            repeat {
                pages.append(try await get("vm.net_log", JSONValue(encoding: NetworkLogRequest(since: since, limit: 1000))))
                since = pages.last!.cursor
            } while pages.last!.remaining > 0
            // All at once: every change of the table costs time.
            var now = lines
            pages.forEach { now.add($0, most: (isReading ? 2 : 1) * NetworkLines.most) }
            if now != lines, !isScrolling { lines = now }
            let before = changed, s: NetworkStatus = try await get("vm.net")
            // What was asked before the end of a change may be older than it.
            if before == changed, changes == 0 { take(s) }
            turn(.on)
        } catch {
            guard !Task.isCancelled else { return }
            let found = await standing()
            if let m = found?.mode, m != mode { mode = m }
            let code = (error as? ViyError)?.code
            if code == .networkControlOff { turn(.withoutControl) } else if found == nil { turn(.gone) } else if code == .vmNotRunning || found?.runs == false { turn(.off) } else {
                // It stops just now, or it is too busy. The next look tells more.
                trouble = Machines.text(error)
            }
        }
    }

    private func turn(_ p: Phase) {
        if trouble != nil { trouble = nil }
        guard p != phase else { return }
        phase = p
        if p != .on, let s = status { recorded = s.capture ?? recorded; status = nil }
    }
    private func take(_ s: NetworkStatus) {
        // Somebody else has ended it, or has begun another one.
        if let c = status?.capture, c.path != s.capture?.path { recorded = c }
        if s != status { status = s }
    }

    private func get<T: Decodable & Sendable>(_ method: String, _ params: JSONValue = .object([:])) async throws -> T {
        guard let ask else { throw CancellationError() }
        return try await Self.answer(ask, method, params)
    }
    /// Read off the main thread: a page of the log has up to a thousand lines.
    private nonisolated static func answer<T: Decodable & Sendable>(_ ask: Ask, _ method: String, _ params: JSONValue) async throws -> T { try await ask(method, params).decode() }

    // MARK: Changing

    /// One after another, each worked out from the rules that hold then: an agent may have changed them too. Answers why it was not done.
    func change(_ f: @escaping (NetworkRules) -> NetworkChange) async -> String? {
        let before = last
        changes += 1
        let mine = Task { () -> String? in
            defer { changes -= 1 }
            _ = await before?.value
            do {
                let now: NetworkStatus = try await get("vm.net"), c = f(now.rules), then = try? now.rules.applying(c)
                // Each request makes macOS there forget its answers of DNS, also one that changes nothing.
                guard then != now.rules else { return nil }
                // That can take seconds, and only then the answer comes. The switch that was clicked must not go back meanwhile.
                if let then { var s = now; s.rules = then; take(s) }
                do { try await take(get("vm.net_set", JSONValue(encoding: c))) } catch { take(now); throw error }
                return nil
            } catch { return Machines.text(error) }
        }
        last = mine
        return await mine.value
    }
    /// The same with an alert when it was refused.
    @discardableResult func apply(_ f: @escaping (inout NetworkChange) -> Void) async -> Bool { await done { _ in var c = NetworkChange(); f(&c); return c } }
    func set(_ f: @escaping (inout NetworkChange) -> Void) { Task { await apply(f) } }
    func remove(_ r: BlockRule) { Task { await done { $0.replacing(r) } } }
    func remove(_ r: DNSRule) { Task { await done { $0.replacing(r) } } }
    @discardableResult private func done(_ f: @escaping (NetworkRules) -> NetworkChange) async -> Bool {
        guard let why = await change(f) else { return true }
        problem = Machines.Problem(title: tr("Couldn't change the network of “%1”", name), text: why)
        return false
    }

    // MARK: Recording packets

    func record() { capture("vm.net_capture_start", tr("Couldn't record the packets")) { self.status?.capture = $0 } }
    func stopRecording() { capture("vm.net_capture_stop", tr("Couldn't stop recording")) { self.status?.capture = nil; self.recorded = $0 } }
    private func capture(_ method: String, _ title: String, _ done: @escaping (NetworkCapture) -> Void) {
        changes += 1
        Task {
            defer { changes -= 1 }
            do { try await done(get(method)) } catch { problem = Machines.Problem(title: title, text: Machines.text(error)) }
        }
    }
}
