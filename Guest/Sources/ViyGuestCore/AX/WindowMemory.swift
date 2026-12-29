import Foundation

/// What applications said about their windows. Asking them again for every list would make each answer as slow as the
/// slowest application; events and a look every second keep it right instead.
public final class WindowMemory<Node: Hashable & Sendable>: @unchecked Sendable {
    /// An application that did not answer is not asked again for this long, and longer each time: one that is starting is soon ready.
    static var silence: ClosedRange<Double> { 0.25...4 }
    /// Some windows are unknown to Accessibility; they are looked for again after this long.
    static var again: Double { 1 }

    private let lock = NSLock()
    private var titles: [String: String?] = [:]
    private var identifiers: [String: String] = [:]
    private var ids: [Node: String] = [:]
    private var nodes: [String: Node] = [:]
    private var focus: [Int32: String] = [:]
    private var missed: [String: Double] = [:]
    private var silent: [Int32: (until: Double, pause: Double)] = [:]

    public init() {}
    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    public func learn(_ id: String, title: String?, identifier: String? = nil, node: Node) {
        locked {
            titles[id] = .some(title); identifiers[id] = identifier
            if let old = nodes[id], old != node { ids[old] = nil }
            nodes[id] = node; ids[node] = id; missed[id] = nil
        }
    }
    public func title(_ id: String) -> String? { locked { titles[id] ?? nil } }
    public func identifier(_ id: String) -> String? { locked { identifiers[id] } }
    public func id(of node: Node) -> String? { locked { ids[node] } }

    /// The window that had the focus when the application last told.
    public func focus(of pid: Int32) -> String? { locked { focus[pid] } }
    public func focused(_ id: String?, of pid: Int32) { locked { focus[pid] = id } }

    /// Nobody told about this window yet, and it is time to ask.
    public func isNew(_ id: String, at now: Double) -> Bool { locked { titles[id] == nil && now >= missed[id] ?? 0 } }
    /// The application was asked; those it did not name have to wait.
    public func asked(_ ids: [String], at now: Double) { locked { for id in ids where titles[id] == nil { missed[id] = now + Self.again } } }

    public func silent(_ pid: Int32, at now: Double) { locked { let pause = min((silent[pid]?.pause ?? Self.silence.lowerBound / 2) * 2, Self.silence.upperBound); silent[pid] = (now + pause, pause) } }
    public func answered(_ pid: Int32) { locked { silent[pid] = nil } }
    public func mayAsk(_ pid: Int32, at now: Double) -> Bool { locked { now >= silent[pid]?.until ?? 0 } }

    /// Forgets windows that are not on the screen any more. One that comes back is asked about again.
    public func keep(_ known: Set<String>) {
        locked {
            for id in titles.keys where !known.contains(id) { titles[id] = nil; identifiers[id] = nil; if let n = nodes.removeValue(forKey: id) { ids[n] = nil } }
            focus = focus.filter { known.contains($0.value) }
            missed = missed.filter { known.contains($0.key) }
        }
    }
}
