import Foundation
import ViyProtocol

/// Remembers which element a reference means, and what it was, so that an action never lands on something else.
public final class RefTable<Node: AXNode>: @unchecked Sendable {
    /// What makes an element the same one for a client. Lists reuse their rows for other content.
    public struct Identity: Equatable, Sendable {
        var role: String, subrole, identifier, name: String?
        init(_ f: AXFacts, _ i: ElementInfo) { role = f.role; subrole = f.subrole; identifier = f.identifier; name = i.name }
    }
    private struct Entry { var node: Node; var identity: Identity; var used: UInt64 }

    private let lock = NSLock()
    private let run: String
    private let capacity: Int
    private var entries: [String: Entry] = [:]
    private var refs: [Node: String] = [:]
    private var counter: UInt64 = 0
    private var time: UInt64 = 0
    private var claimed: Set<Node> = []

    /// `run` keeps references of an earlier process from meaning something here.
    public init(capacity: Int = 10_000, run: String = String(UInt32.random(in: 0..<(36 * 36 * 36)), radix: 36)) { self.capacity = capacity; self.run = run }

    public func ref(_ node: Node, _ facts: AXFacts, _ info: ElementInfo) -> String {
        lock.lock(); defer { lock.unlock() }
        time += 1
        let identity = Identity(facts, info)
        if let old = refs[node] {
            if entries[old]?.identity == identity { entries[old]?.used = time; return old }
            // The same element with other content: whoever holds the old reference must not act on it.
            entries[old] = nil
        }
        counter += 1
        let new = "e\(run)-\(counter)"
        entries[new] = Entry(node: node, identity: identity, used: time); refs[node] = new
        if entries.count > capacity + capacity / 10 { evict() }
        return new
    }

    public func find(_ ref: String) throws -> (node: Node, identity: Identity) {
        lock.lock(); defer { lock.unlock() }
        guard let e = entries[ref] else { throw Self.stale(ref) }
        time += 1; entries[ref]?.used = time
        return (e.node, e.identity)
    }

    /// After an action of ours the element may have another name and is still the one the client means.
    public func update(_ ref: String, _ facts: AXFacts, _ info: ElementInfo) {
        lock.lock(); defer { lock.unlock() }
        entries[ref]?.identity = Identity(facts, info)
    }

    public func remove(_ ref: String) {
        lock.lock(); defer { lock.unlock() }
        if let e = entries.removeValue(forKey: ref) { refs[e.node] = nil }
    }

    /// Takes scroll areas for one who scrolls; false while somebody else has one of them.
    func claim(_ areas: [Node]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard claimed.isDisjoint(with: areas) else { return false }
        claimed.formUnion(areas)
        return true
    }
    func release(_ areas: [Node]) { lock.lock(); defer { lock.unlock() }; claimed.subtract(areas) }

    private func evict() {
        for (ref, e) in entries.sorted(by: { $0.value.used < $1.value.used }).prefix(entries.count - capacity) { entries[ref] = nil; refs[e.node] = nil }
    }

    public static func stale(_ ref: String) -> ViyError {
        ViyError(.staleRef, "\"\(ref)\" no longer means the same element.", hint: "Read the elements again and use a new ref.")
    }
}
