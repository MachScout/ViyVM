import Foundation
import ViyProtocol

public struct TreeLimits: Sendable {
    public var depth = 30, count = 500, seconds = 5.0
    /// Time an application may waste by not answering before the rest of it is skipped.
    public var silence = 1.5
    /// Estimated size of the answer; it has to fit into one message.
    public var bytes = 800_000
    /// Groups with an identifier count as something.
    public var identified = false
    public init(depth: Int = 30, count: Int = 500, seconds: Double = 5) { self.depth = depth; self.count = count; self.seconds = seconds }

    public init(_ r: ElementsRequest) throws {
        self.init(depth: r.depth ?? 30, count: r.limit ?? 500, seconds: r.seconds ?? 5)
        identified = r.identified == true
        guard (0...100).contains(depth), (1...5000).contains(count), (0.1...30).contains(seconds) else {
            throw ViyError(.badRequest, "Limits are depth 0–100, limit 1–5000, seconds 0.1–30.")
        }
    }
}

/// Reads elements top down within limits, so that a huge or hung application can't hold the answer.
public struct TreeReader<Node: AXNode> {
    public private(set) var elements: [ElementInfo] = []
    public private(set) var truncated: Set<String> = []
    private let limits: TreeLimits
    private let clock: () -> Double
    private let deadline: Double
    private let ref: (Node, AXFacts, ElementInfo) -> String
    private var seen: Set<Node> = []
    private var bytes = 0
    private var silence = 0.0

    private struct Silent: Error {}

    public init(limits: TreeLimits, clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, ref: @escaping (Node, AXFacts, ElementInfo) -> String) {
        self.limits = limits; self.clock = clock; self.ref = ref; deadline = clock() + limits.seconds
    }

    /// Reads the roots of one application. False when it stopped answering.
    public mutating func read(_ roots: [Node]) -> Bool {
        silence = 0
        // Not recursive: web pages nest deeper than a thread's stack allows.
        var waiting = roots.reversed().map { ($0, 0) }
        do {
            while let (node, depth) = waiting.popLast() { waiting += try visit(node, depth).reversed() }
        } catch { return false }
        return true
    }

    /// Nil when the element gave nothing. Silence adds up over the whole application.
    private mutating func ask<T>(_ question: () throws -> T) throws -> T? {
        // A page that is loading keeps the browser busy for a moment, so one missed answer is asked for again.
        for _ in 0..<3 {
            let start = clock()
            do { return try question() } catch AXFailure.timeout {
                silence += clock() - start
                if silence >= limits.silence { throw Silent() }
            } catch { return nil }
        }
        truncated.insert("no_answer")
        return nil
    }

    /// Adds one element and gives those below it.
    private mutating func visit(_ node: Node, _ depth: Int) throws -> [(Node, Int)] {
        guard depth <= limits.depth else { truncated.insert("depth"); return [] }
        guard elements.count < limits.count, seen.count < limits.count * 20 else { truncated.insert("limit"); return [] }
        guard clock() < deadline else { truncated.insert("time"); return [] }
        guard bytes < limits.bytes else { truncated.insert("size"); return [] }
        guard seen.insert(node).inserted, let (facts, found) = try ask({ try node.describe() }) else { return [] }

        var info = found, below = depth, children: [Node]?
        // Asking a closed submenu for its items makes the application fill it. For Share in the File menu that means
        // asking every sharing extension, and the application hangs for many seconds.
        let closed = facts.role == "AXMenuItem" && depth > 0 && !facts.selected
        if closed {
            children = try ask { try node.children(facts) }
            if children?.isEmpty == false { info.states.append("submenu"); children = [] }
        }
        if !Self.isPlainGroup(facts, info) || depth == 0 || limits.identified && info.identifier != nil {
            info.depth = depth
            info.ref = ref(node, facts, info)
            elements.append(info)
            // JSON may escape every character of a text.
            var text = (info.name?.utf8.count ?? 0) + (info.label?.utf8.count ?? 0) + (info.identifier?.utf8.count ?? 0)
            if case .string(let s) = info.value { text += s.utf8.count }
            bytes += 350 + text * 2
            below += 1
        }
        // What is inside a password field would give its text away.
        if facts.isSecure { return [] }
        return try (children ?? ask { try node.children(facts) } ?? []).map { ($0, below) }
    }

    /// Groups that only hold others together would fill the list, above all in web pages.
    static func isPlainGroup(_ f: AXFacts, _ i: ElementInfo) -> Bool {
        ["AXGroup", "AXUnknown", "AXSplitGroup", "AXLayoutArea"].contains(f.role) && i.name == nil && i.value == nil && !f.focused
            && !i.actions.contains(ElementAction.press.rawValue)
    }
}
