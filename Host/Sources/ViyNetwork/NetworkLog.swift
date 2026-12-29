import Foundation
import ViyProtocol

/// One connection as the engine follows it.
final class Flow {
    struct Key: Hashable { var proto: Packet.Proto, port: Int, address: IPAddress, remotePort: Int }
    let key: Key
    var record: NetworkConnection
    let start: Double
    var last: Double
    /// When it ended.
    var end: Double?
    var version = 0
    /// Change with which it began or last sent something.
    var acted = 0
    /// Next byte expected each way.
    var nextOut: UInt32?, nextIn: UInt32?
    var finOut = false, finIn = false
    /// Its beginning, until the name of the server is found.
    var greeting: [UInt8]? = []
    /// The name was said in the connection itself, not guessed from DNS.
    var named = false
    var verdict: BlockRule.How?

    init(_ key: Key, _ record: NetworkConnection, now: Double) { self.key = key; self.record = record; start = now; last = now }
    var ended: Bool { end != nil }
}

final class Lookup {
    var record: NetworkLookup
    let start: Double
    var version = 0
    init(_ record: NetworkLookup, now: Double) { self.record = record; start = now }
}

/// The last connections and questions to DNS. Every change gets the next number, which is what a cursor holds.
final class NetworkLog {
    private let capacity: Int, run: String
    private(set) var flows: [Flow] = [], lookups: [Lookup] = []
    private(set) var version = 0
    private(set) var lookupCount = 0
    private var ids = 0
    /// Newest change that is no longer here.
    private var forgotten = 0

    init(capacity: Int, run: String) { self.capacity = capacity; self.run = run }

    func nextID() -> Int { ids += 1; return ids }
    func touch(_ f: Flow) { version += 1; f.version = version }
    func touch(_ l: Lookup) { version += 1; l.version = version }

    /// Answers with the flows that had to go.
    func add(_ f: Flow) -> [Flow] {
        flows.append(f); touch(f)
        guard flows.count > capacity + capacity / 10 else { return [] }
        // Ended ones go first; an open one only when there are too many of them.
        var spare = flows.count - capacity, gone: [Flow] = []
        for onlyEnded in [true, false] where spare > 0 {
            flows.removeAll { f in
                guard spare > 0, f.ended || !onlyEnded else { return false }
                spare -= 1; gone.append(f); forgotten = max(forgotten, f.version); return true
            }
        }
        return gone
    }
    func add(_ l: Lookup) {
        lookups.append(l); touch(l); lookupCount += 1
        if lookups.count > capacity + capacity / 10 {
            let n = lookups.count - capacity
            forgotten = max(forgotten, lookups.prefix(n).map(\.version).max()!); lookups.removeFirst(n)
        }
    }

    /// Number in a cursor; from another run everything counts as new.
    func position(_ cursor: String) throws -> Int {
        let parts = cursor.split(separator: "-")
        guard parts.count == 2, let v = Int(parts[1]) else { throw ViyError(.badRequest, "Bad cursor \"\(cursor)\".") }
        return parts[0] == run && v <= version ? v : 0
    }

    var cursor: String { "\(run)-\(version)" }

    func page(_ r: NetworkLogRequest, now: Double) throws -> NetworkLogPage {
        let limit = r.limit ?? 100
        guard (1...1000).contains(limit) else { throw ViyError(.badRequest, "limit must be 1 to 1000.") }
        var after = 0, gap = false
        if let since = r.since {
            let parts = since.split(separator: "-")
            guard parts.count == 2, let v = Int(parts[1]) else { throw ViyError(.badRequest, "Bad cursor \"\(since)\".") }
            if parts[0] == run, v <= version { after = v; gap = v < forgotten } else { gap = true }
        }
        let host = try r.host.map(HostPattern.init)
        var all: [(version: Int, flow: Flow?, lookup: Lookup?)] = []
        if r.kind != .lookups {
            for f in flows where f.version > after && (host.map { h in f.record.host.map(h.fits) ?? false || h.fits(f.key.address) } ?? true) { all.append((f.version, f, nil)) }
        }
        if r.kind != .connections {
            for l in lookups where l.version > after && (host.map { h in h.fits(l.record.name) || l.record.answers.contains { IPAddress($0).map(h.fits) ?? false } } ?? true) { all.append((l.version, nil, l)) }
        }
        all.sort { $0.version < $1.version }
        let shown = r.since == nil ? all.suffix(limit) : all.prefix(limit)
        let rest = r.since == nil ? 0 : all.count - shown.count
        return NetworkLogPage(connections: shown.compactMap { $0.flow.map { Self.show($0, now) } }.sorted { $0.id < $1.id },
                              lookups: shown.compactMap { $0.lookup?.record }.sorted { $0.id < $1.id },
                              cursor: rest > 0 ? "\(run)-\(shown.last!.version)" : cursor, remaining: rest, gap: gap ? true : nil)
    }

    static func show(_ f: Flow, _ now: Double) -> NetworkConnection {
        var r = f.record
        r.seconds = (((f.end ?? now) - f.start) * 1000).rounded() / 1000
        return r
    }

    /// Ends what shows its end only by silence.
    func sweep(_ now: Double) {
        for f in flows where !f.ended {
            let quiet = now - f.last, state: NetworkConnection.State?
            switch (f.key.proto, f.record.state) {
            // The guest repeats its first packet for 75 seconds; an application that gives up says nothing.
            case (.tcp, .connecting): state = quiet > 20 || now - f.start > 76 ? .noAnswer : nil
            case (.udp, .connecting): state = quiet > 5 ? .noAnswer : nil
            case (.udp, _): state = quiet > 30 ? .closed : nil
            default: state = nil
            }
            if let state { f.record.state = state; f.end = f.last; touch(f) }
        }
        for l in lookups.reversed() {
            if now - l.start > 60 { break }
            if l.record.result == "waiting", now - l.start > 5 { l.record.result = "no_answer"; touch(l) }
        }
    }
}
