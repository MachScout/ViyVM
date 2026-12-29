import Foundation
import ViyProtocol

/// Brings an element into view that does not offer `AXScrollToVisible`, by the scroll areas around it. Every step is checked by where the
/// element is afterwards: scroll bars take a value and do nothing, or call themselves disabled and work.
struct Revealer<Node: AXNode> {
    /// `late`: the time ran out on the way.
    enum Outcome: Equatable { case visible, hidden, noArea, late }
    /// The element shows something else now: lists reuse their rows while they scroll.
    struct Reused: Error {}
    private let refs: RefTable<Node>, pause: (Double) -> Void, now: () -> Double, end: Double
    /// Seconds for all of it, the answers of the application included. A click by element has five, and the host waits ten for an answer.
    static var patience: Double { 3 }
    init(refs: RefTable<Node>, pause: @escaping (Double) -> Void, now: @escaping () -> Double) { self.refs = refs; self.pause = pause; self.now = now; end = now() + Self.patience }
    private var isLate: Bool { now() >= end }

    private enum Axis: CaseIterable {
        case vertical, horizontal
        func start(_ r: Rect) -> Double { self == .vertical ? r.y : r.x }
        func length(_ r: Rect) -> Double { self == .vertical ? r.height : r.width }
        var bar: String { self == .vertical ? "AXVerticalScrollBar" : "AXHorizontalScrollBar" }
        /// Shows what lies further on, or before.
        func page(on: Bool) -> String { self == .vertical ? on ? "AXScrollDownByPage" : "AXScrollUpByPage" : on ? "AXScrollRightByPage" : "AXScrollLeftByPage" }
        /// All of it can be seen, or as much as the area can show.
        func shows(_ f: Rect, in a: Rect) -> Bool {
            min(start(f) + length(f), start(a) + length(a)) - max(start(f), start(a)) >= max(1, min(length(f), length(a)) - 1)
        }
        /// How far it has to move to be in the middle.
        func way(_ f: Rect, to a: Rect) -> Double { start(a) + length(a) / 2 - start(f) - length(f) / 2 }
    }

    /// `offered` is the action by which the element does it itself.
    func reveal(_ node: Node, offered: String? = nil) throws -> Outcome {
        let around = try areas(node), facts = try node.facts()
        // Two at once would scroll the same area against each other.
        while !refs.claim(around) {
            if isLate { return .late }
            pause(0.05)
        }
        defer { refs.release(around) }
        if let offered { try node.perform(offered) }
        guard !around.isEmpty else { return .noArea }
        let target = Target(node: node, facts: facts)
        if offered != nil { _ = try settle(target, .vertical, from: nil) }
        // Innermost first: the outer ones then only have to show the part that matters.
        for area in around {
            for axis in Axis.allCases {
                for step in [bar, pages, wheel] where try !isLate && !shown(target, area, axis) { try step(target, area, axis) }
                guard try shown(target, area, axis) else { return isLate ? .late : .hidden }
            }
        }
        return .visible
    }

    private func areas(_ node: Node) throws -> [Node] {
        var out: [Node] = [], next = try node.related("AXParent")
        for _ in 0..<60 {
            guard let e = next else { break }
            let f = try e.facts()
            if ["AXWindow", "AXSheet", "AXDrawer", "AXMenu", "AXPopover", "AXApplication"].contains(f.role) { break }
            if f.role == "AXScrollArea", let r = f.frame, r.width > 0, r.height > 0 { out.append(e) }
            next = try e.related("AXParent")
        }
        return out
    }

    /// What has to be seen, as it was at the start.
    private struct Target { let node: Node, facts: AXFacts }

    private func frame(_ n: Node) throws -> Rect { guard let f = try n.facts().frame else { throw AXFailure.unsupported }; return f }
    private func frame(_ t: Target) throws -> Rect {
        let f = try t.node.facts()
        guard f.role == t.facts.role, f.subrole == t.facts.subrole, f.identifier == t.facts.identifier, f.name == t.facts.name else { throw Reused() }
        guard let r = f.frame else { throw AXFailure.unsupported }
        return r
    }
    private func shown(_ n: Target, _ area: Node, _ axis: Axis) throws -> Bool { try axis.shows(frame(n), in: frame(area)) }

    /// How far it moved, once it rests. Without a start it only waits for the rest.
    private func settle(_ n: Target, _ axis: Axis, from: Double?) throws -> Double {
        var last = try axis.start(frame(n)), still = 0.0
        let began = now()
        while !isLate, now() - began < 1.5 {
            pause(0.05)
            let place = try axis.start(frame(n))
            if place == last { still += 0.05 } else { still = 0; last = place }
            // Nothing at all may be the beginning of a slow answer.
            if still >= (last == from ? 0.3 : 0.1) - 0.001 { break }
        }
        return last - (from ?? last)
    }

    private func bar(_ n: Target, _ area: Node, _ axis: Axis) throws {
        guard let bar = try area.related(axis.bar), try bar.canSetValue(), var value = try bar.value()?.number else { return }
        var slope: Double?
        for _ in 0..<12 {
            let from = try frame(n), way = try axis.way(from, to: frame(area))
            // The first step finds out how far a part of the bar goes.
            let next = min(1, max(0, value + (slope.map { way / $0 } ?? (way < 0 ? 0.1 : -0.1))))
            guard abs(next - value) > 1e-6 else { return }
            do { try bar.set(value: .double(next)) } catch let e as AXFailure where e != .timeout && e != .gone { return }
            let moved = try settle(n, axis, from: axis.start(from))
            if try abs(moved) < 0.5 || shown(n, area, axis) || isLate { return }
            slope = moved / (next - value); value = try bar.value()?.number ?? next
        }
    }

    private func pages(_ n: Target, _ area: Node, _ axis: Axis) throws {
        let can = try area.actionNames()
        for _ in 0..<50 {
            let from = try frame(n), name = try axis.page(on: axis.way(from, to: frame(area)) < 0)
            guard can.contains(name) else { return }
            do { try area.perform(name) } catch let e as AXFailure where e != .timeout && e != .gone { return }
            if try abs(settle(n, axis, from: axis.start(from))) < 0.5 || shown(n, area, axis) || isLate { return }
        }
    }

    private func wheel(_ n: Target, _ area: Node, _ axis: Axis) throws {
        var sign = 1.0, went = false
        for _ in 0..<12 {
            let from = try frame(n), way = try axis.way(from, to: frame(area)), a = try frame(area)
            guard try area.wheel(at: (a.x + a.width / 2, a.y + a.height / 2), by: axis == .vertical ? (0, way * sign) : (way * sign, 0)) else { return }
            let moved = try settle(n, axis, from: axis.start(from))
            if try shown(n, area, axis) || isLate { return }
            // It went the other way, or could not go there because it was at the end.
            if abs(moved) < 0.5 ? sign > 0 && !went : moved * way < 0 { sign = -sign } else if abs(moved) < 0.5 { return }
            went = went || abs(moved) >= 0.5
        }
    }
}

extension JSONValue {
    var number: Double? {
        switch self {
        case .int(let i): Double(i)
        case .double(let d): d
        default: nil
        }
    }
}
