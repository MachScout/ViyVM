import Foundation
import Testing
import ViyProtocol
@testable import ViyGuestCore

/// Time that only passes by pauses and by the answers of an application.
private final class Clock: @unchecked Sendable { var now = 0.0 }

/// A scroll area 100 high with 1000 of content, or something in it.
private final class Part: AXNode, @unchecked Sendable {
    enum Way { case bar, pages, wheel, wheelTurned }
    let role: String, offset: Double, height: Double
    var parent: Part?, scroll: Part?, way: Way?, names: [String] = []
    /// How far the content is scrolled down; only of an area.
    var at = 0.0, done: [String] = []
    /// What a look at it costs, and what else happens then.
    var onLook: () -> Void = {}, title: String?
    init(_ role: String, offset: Double = 0, height: Double = 20, in parent: Part? = nil) { self.role = role; self.offset = offset; self.height = height; self.parent = parent }
    static func area(_ way: Way?, in parent: Part? = nil, offset: Double = 0) -> Part {
        let a = Part("AXScrollArea", offset: offset, height: 100, in: parent), b = Part("AXScrollBar", in: a)
        a.way = way; a.scroll = b
        if way == .pages { a.names = ["AXScrollUpByPage", "AXScrollDownByPage"] }
        return a
    }
    static func == (a: Part, b: Part) -> Bool { a === b }
    func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }

    private var top: Double { (parent.map { $0.top - $0.at } ?? 0) + offset }
    private func move(_ by: Double) { at = min(900, max(0, at + by)) }
    func facts() throws -> AXFacts { onLook(); var f = AXFacts(role: role, title: title ?? role); f.frame = Rect(x: 0, y: top, width: 50, height: height); return f }
    func value() throws -> JSONValue? { role == "AXScrollBar" ? parent!.at == 0 ? .int(0) : .double(parent!.at / 900) : nil }
    func canSetValue() throws -> Bool { role == "AXScrollBar" }
    func actionNames() throws -> [String] { names }
    func children(_: AXFacts) throws -> [Part] { [] }
    func label() throws -> String? { nil }
    func perform(_ a: String) throws { done.append(a); if way == .pages { move(a == "AXScrollDownByPage" ? 90 : -90) } }
    // A bar without this way takes the value and does nothing.
    func set(value: JSONValue) throws { parent!.done.append("bar"); if parent!.way == .bar, case .double(let v) = value { parent!.at = v * 900 } }
    func focus() throws {}
    func related(_ name: String) throws -> Part? { name == "AXParent" ? parent : name == "AXVerticalScrollBar" ? scroll : nil }
    func wheel(at p: (x: Double, y: Double), by d: (x: Double, y: Double)) throws -> Bool {
        done.append("wheel")
        if way == .wheel { move(-d.y) } else if way == .wheelTurned { move(d.y) }
        return true
    }
    var isSeen: Bool { let a = parent!; return top >= a.top && top + height <= a.top + a.height }
}

@Suite struct RevealerTests {
    private let clock = Clock(), refs = RefTable<Part>(run: "r")
    private func reveal(_ n: Part) throws -> Revealer<Part>.Outcome { try Revealer(refs: refs, pause: { [clock] in clock.now += $0 }, now: { [clock] in clock.now }).reveal(n) }
    private func act(_ n: Part, _ onPause: @escaping () -> Void = {}) throws -> ElementActionResult {
        var actor = ElementActor(refs: refs); actor.pause = { [clock] in clock.now += $0; onPause() }; actor.now = { [clock] in clock.now }
        let (f, i) = try n.describe()
        return try actor.act(.init(ref: refs.ref(n, f, i), action: .scrollToVisible))
    }

    @Test(arguments: [Part.Way.bar, .pages, .wheel, .wheelTurned]) fileprivate func eachWayWorksInBothDirections(_ way: Part.Way) throws {
        for (offset, start) in [(700.0, 0.0), (980, 0), (0, 900), (40, 500), (103, 0)] {
            let a = Part.area(way), n = Part("AXButton", offset: offset, in: a); a.at = start
            #expect(!n.isSeen)
            #expect(try reveal(n) == .visible && n.isSeen, "\(way) \(offset) from \(start): at \(a.at)")
        }
    }

    @Test func whatIsSeenStays() throws {
        let a = Part.area(.bar), n = Part("AXButton", offset: 30, in: a)
        #expect(try reveal(n) == .visible && a.done.isEmpty)
        // Higher than the area: it only has to fill it.
        let tall = Part("AXGroup", offset: 0, height: 400, in: a)
        #expect(try reveal(tall) == .visible && a.done.isEmpty)
    }

    @Test func anAreaInsideAnother() throws {
        let outer = Part.area(.wheel), inner = Part.area(.bar, in: outer, offset: 500), n = Part("AXButton", offset: 600, in: Part("AXGroup", height: 1000, in: inner))
        #expect(try reveal(n) == .visible && inner.at > 0 && outer.at > 0)
        #expect(try n.facts().frame!.y >= 0 && n.facts().frame!.maxY <= 100)
    }

    @Test func whatDoesNotScrollEnds() throws {
        let a = Part.area(nil), n = Part("AXButton", offset: 700, in: a)
        #expect(try reveal(n) == .hidden && a.done == ["bar", "wheel", "wheel"])
        #expect(try reveal(Part("AXButton")) == .noArea)
        // A menu, a popover or a window is not scrolled by what it hangs from.
        #expect(try reveal(Part("AXMenuItem", in: Part("AXMenu", offset: 700, in: a))) == .noArea)
        let behind = Part.area(.bar), list = Part.area(.bar, in: Part("AXPopover", offset: 700, in: behind))
        #expect(try reveal(Part("AXButton", offset: 500, in: list)) == .visible && list.at > 0 && behind.at == 0 && behind.done.isEmpty)
    }

    @Test func aSlowApplicationCountsInFull() throws {
        // Pages of 90 over a long way, and every look takes a while.
        let a = Part.area(.pages), n = Part("AXButton", offset: 900, in: a)
        n.onLook = { [clock] in clock.now += 0.1 }
        #expect(try reveal(n) == .late)
        #expect(clock.now < 4 && a.at > 0, "\(clock.now)")
        // It goes on from there when it is asked again.
        var asked = 1
        while asked < 9, try reveal(n) == .late { asked += 1 }
        #expect(n.isSeen)
        a.at = 0
        #expect { try act(n) } throws: { ($0 as? ViyError)?.code == .timeout }
    }

    @Test func twoDoNotScrollTheSameArea() throws {
        let outer = Part.area(.bar), inner = Part.area(.bar, in: outer, offset: 0), n = Part("AXButton", offset: 700, in: inner)
        // Somebody has the outer one, and is done with it after a second.
        #expect(refs.claim([outer]))
        var early = 0
        let r = try act(n) { if clock.now > 1 { refs.release([outer]) } else { early += inner.done.count } }
        #expect(r.outcome == .changed && early == 0)
        #expect(n.isSeen && refs.claim([outer, inner]))
        // Kept for good, it does not wait for good.
        clock.now = 0; inner.at = 0; inner.done = []
        #expect(try reveal(n) == .late && inner.done.isEmpty && clock.now < 3.2)
        refs.release([outer, inner])
        // An error gives it back too.
        #expect { try act(Part("AXButton", offset: 700, in: .area(nil))) } throws: { ($0 as? ViyError)?.code == .actionUnsupported }
        #expect(try reveal(n) == .visible)
    }

    @Test func aRowThatWasReusedIsAnotherOne() throws {
        let a = Part.area(.bar), row = Part("AXButton", offset: 700, in: a); row.title = "Row 25"
        row.onLook = { [unowned row, unowned a] in if a.at > 0 { row.title = "Row 3" } }
        #expect { try act(row) } throws: { ($0 as? ViyError)?.code == .staleRef }
        // It does not run after the other content.
        #expect(a.done.count == 1)
        // The same where the element scrolls by itself, and without any area around it.
        let own = Part("AXButton", in: Part("AXWindow", height: 900)); own.title = "Row 25"; own.names = ["AXScrollToVisible"]
        own.onLook = { [unowned own] in if !own.done.isEmpty { own.title = "Row 3" } }
        #expect { try act(own) } throws: { ($0 as? ViyError)?.code == .staleRef }
    }

    @Test func theActionTellsWhatCameOfIt() throws {
        let a = Part.area(.bar), n = Part("AXButton", offset: 700, in: a)
        #expect(try act(n).outcome == .changed)
        #expect(try act(n).outcome == .unchanged)
        #expect { try act(Part("AXButton", offset: 700, in: .area(nil))) } throws: { ($0 as? ViyError)?.code == .actionUnsupported }
        // One that can do it itself does it, and nothing else is needed.
        let own = Part("AXButton", offset: 30, in: a); own.names = ["AXScrollToVisible"]; a.at = 0; a.done = []
        #expect(try act(own).outcome == .unchanged && own.done == ["AXScrollToVisible"] && a.done.isEmpty)
    }
}
