import Foundation
import Testing
import ViyProtocol
@testable import ViyGuestCore

/// An element of a made-up application.
final class Fake: AXNode, @unchecked Sendable {
    var f: AXFacts, text: JSONValue?, below: [Fake], names: [String], settable = false, labelText: String?
    var failure: AXFailure?, actionFailure: AXFailure?, valueReads = 0, performed: [String] = []
    var onAct: (Fake) -> Void = { _ in }
    var onRead: () -> Void = {}
    var above: Fake?, address: String?
    init(_ role: String, _ title: String? = nil, value: JSONValue? = nil, actions: [String] = [], _ below: [Fake] = []) {
        f = AXFacts(role: role, title: title); text = value; names = actions; self.below = below
    }
    static func == (a: Fake, b: Fake) -> Bool { a === b }
    func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }
    func check() throws { onRead(); if let failure { throw failure } }
    func facts() throws -> AXFacts { try check(); return f }
    func value() throws -> JSONValue? { valueReads += 1; return text }
    func canSetValue() throws -> Bool { settable }
    func actionNames() throws -> [String] { names }
    func children(_: AXFacts) throws -> [Fake] { below }
    func related(_ a: String) throws -> Fake? { try check(); return a == "AXParent" ? above : nil }
    func pageAddress() throws -> String? { try check(); return address }
    func label() throws -> String? { labelText }
    func perform(_ a: String) throws { performed.append(a); onAct(self); if let actionFailure { throw actionFailure } }
    func set(value: JSONValue) throws { if let actionFailure { throw actionFailure }; text = value; onAct(self) }
    func focus() throws { if let actionFailure { throw actionFailure }; f.focused = true }
}

@Suite struct TreeReaderTests {
    private func read(_ roots: [Fake], _ l: TreeLimits = .init(), clock: @escaping () -> Double = { 0 }) -> (TreeReader<Fake>, Bool) {
        var n = 0
        var r = TreeReader<Fake>(limits: l, clock: clock) { _, _, _ in n += 1; return "e\(n)" }
        let ok = r.read(roots)
        return (r, ok)
    }

    @Test func parentsComeBeforeChildrenInOrder() {
        let tree = Fake("AXWindow", "Main", [Fake("AXToolbar", "Bar", [Fake("AXButton", "Save", actions: ["AXPress", "AXCancel"])]), Fake("AXStaticText", value: .string("Hi"))])
        let (r, ok) = read([tree])
        #expect(ok && r.truncated.isEmpty)
        #expect(r.elements.map { "\($0.depth) \($0.role) \($0.name ?? "-")" } == ["0 Window Main", "1 Toolbar Bar", "2 Button Save", "1 StaticText -"])
        #expect(r.elements[2].actions == ["press"] && r.elements[3].value == .string("Hi"))
    }

    @Test func groupsWithoutMeaningAreSkippedButNotTheirContent() {
        let named = Fake("AXGroup", "Results", [Fake("AXButton", "B")])
        let (r, _) = read([Fake("AXWindow", "W", [Fake("AXGroup", nil, [Fake("AXGroup", nil, [Fake("AXButton", "A")]), named])])])
        #expect(r.elements.map { "\($0.depth) \($0.name ?? "-")" } == ["0 W", "1 A", "1 Results", "2 B"])
    }

    @Test func identifiersAreToldUnlessMacOSMadeThemUp() {
        func group(_ id: String?, _ below: [Fake]) -> Fake { let g = Fake("AXGroup", nil, below); g.f.identifier = id; return g }
        let ok = Fake("AXButton", "OK"); ok.f.identifier = "OKButton"
        let w = Fake("AXWindow", "W", [group("form", [ok]), group("_NS:12", [Fake("AXButton", "A")]), group("", [])]); w.f.identifier = "_NS:34"
        #expect(read([w]).0.elements.map { "\($0.depth) \($0.role) \($0.identifier ?? "-")" } == ["0 Window -", "1 Button OKButton", "1 Button -"])
        var l = TreeLimits(); l.identified = true
        #expect(read([w], l).0.elements.map { "\($0.depth) \($0.role) \($0.identifier ?? "-")" } == ["0 Window -", "1 Group form", "2 Button OKButton", "1 Button -"])
        #expect(try! TreeLimits(ElementsRequest(identified: true)).identified && !TreeLimits(ElementsRequest()).identified)
    }

    @Test func limits() {
        let wide = Fake("AXWindow", "W", (0..<50).map { Fake("AXButton", "\($0)") })
        #expect(read([wide], .init(count: 10)).0.elements.count == 10 && read([wide], .init(count: 10)).0.truncated == ["limit"])
        let deep = Fake("AXWindow", "0", [Fake("AXRow", "1", [Fake("AXRow", "2", [Fake("AXRow", "3")])])])
        #expect(read([deep], .init(depth: 1)).0.elements.count == 2 && read([deep], .init(depth: 1)).0.truncated == ["depth"])
        var now = 0.0
        #expect(read([wide], .init(seconds: 5), clock: { now += 1; return now }).0.truncated == ["time"])
        let long = Fake("AXWindow", "W", (0..<900).map { _ in Fake("AXStaticText", value: .string(String(repeating: "x", count: 3000))) })
        let (big, _) = read([long], .init(count: 5000))
        #expect(big.truncated == ["size"])
        #expect(try! JSONEncoder().encode(big.elements).count < Frame.maxJSON)
        #expect(throws: ViyError.self) { try TreeLimits(ElementsRequest(limit: 0)) }
        #expect(throws: ViyError.self) { try TreeLimits(ElementsRequest(seconds: 100)) }
    }

    @Test func aCycleAndAVeryDeepTreeEnd() {
        let a = Fake("AXWindow", "a"), b = Fake("AXRow", "b", [a]); a.below = [b, b]
        #expect(read([a]).0.elements.count == 2)
        var deep = Fake("AXButton", "bottom")
        for _ in 0..<1000 { deep = Fake("AXGroup", nil, [deep]) }
        #expect(read([Fake("AXWindow", "W", [deep])]).0.elements.map(\.name) == ["W", "bottom"])
    }

    @Test func aHungApplicationIsLeftAndTheNextOneIsRead() {
        var now = 0.0
        let hung = Fake("AXWindow", "hung", (0..<100).map { _ in let f = Fake("AXButton"); f.failure = .timeout; f.onRead = { now += 0.25 }; return f })
        var r = TreeReader<Fake>(limits: .init(), clock: { now }) { _, _, _ in "e" }
        let answered = r.read([hung])
        #expect(!answered)
        #expect(now == 1.5)
        let next = r.read([Fake("AXWindow", "fine")])
        #expect(next)
        #expect(r.elements.map(\.name) == ["hung", "fine"])
    }

    @Test func aMissedAnswerIsAskedForAgainAndALostPartIsTold() {
        let busy = Fake("AXButton", "busy"); var left = 2
        busy.failure = .timeout; busy.onRead = { left -= 1; if left == 0 { busy.failure = nil } }
        let (r, ok) = read([Fake("AXWindow", "W", [busy])])
        #expect(ok && r.truncated.isEmpty && r.elements.map(\.name) == ["W", "busy"])
        busy.failure = .timeout; busy.onRead = {}
        let (lost, still) = read([Fake("AXWindow", "W", [busy, Fake("AXButton", "next")])])
        #expect(still && lost.truncated == ["no_answer"] && lost.elements.map(\.name) == ["W", "next"])
    }

    @Test func elementsThatVanishMeanwhileAreSkipped() {
        let gone = Fake("AXButton", "gone"); gone.failure = .gone
        let (r, ok) = read([Fake("AXWindow", "W", [gone, Fake("AXButton", "here")])])
        #expect(ok && r.elements.map(\.name) == ["W", "here"])
    }

    @Test func closedSubmenusAreOnlyReadWhenAskedFor() {
        let inner = Fake("AXMenu", nil, [Fake("AXMenuItem", "AirDrop")])
        let share = Fake("AXMenuItem", "Share", [inner])
        inner.onRead = { inner.performed.append("filled") }
        let menu = Fake("AXMenu", nil, [Fake("AXMenuItem", "Save"), share])
        let (r, _) = read([menu])
        #expect(r.elements.map(\.name) == [nil, "Save", "Share"] && r.elements[2].states == ["submenu"] && inner.performed.isEmpty)
        #expect(read([share]).0.elements.map(\.name) == ["Share", nil, "AirDrop"])
        // Open on the screen it is already filled.
        share.f.selected = true
        #expect(read([menu]).0.elements.last?.name == "AirDrop")
    }

    @Test func passwordsAreNotEvenAskedFor() {
        let web = Fake("AXTextField", "Password", value: .string("hunter2"), [Fake("AXStaticText", value: .string("hunter2"))])
        web.f.subrole = "AXSecureTextField"
        let native = Fake("AXSecureTextField", value: .string("hunter2")); native.labelText = "PIN"
        let (r, _) = read([Fake("AXWindow", "W", [web, native])])
        #expect(web.valueReads == 0 && native.valueReads == 0)
        #expect(r.elements.count == 3 && !"\(r.elements)".contains("hunter2"))
        #expect(r.elements[1].states == ["secure"] && r.elements[2].name == "PIN")
    }
}

@Suite struct TitleWithContentTests {
    private func title(_ title: String?, _ value: JSONValue?, role: String = "AXTextField", later: String? = nil) -> String? {
        var f = AXFacts(role: role, title: title); f.takeContentOutOfTitle { value.map { (later ?? title ?? "", $0) } }; return f.title
    }

    private func title(_ t: String?, _ value: String, role: String = "AXTextField", later: String? = nil) -> String? { title(t, .string(value), role: role, later: later) }

    @Test func whatStandsInAFieldIsNoPartOfItsName() {
        #expect(title("Mail anna", "anna") == "Mail" && title("Mail", "") == "Mail" && title("Mail", nil) == "Mail" && title(nil, "anna") == nil)
        #expect(title("Notes one two", " one\ntwo ", role: "AXTextArea") == "Notes")
        #expect(title("From 5 km", "5") == "From km" && title("5 or more 5", "5") == "5 or more")
        // Part of a word is something else, and a name of nothing is no name.
        #expect(title("Port 8080", "80") == "Port 8080" && title("anna", "anna") == "anna")
        #expect(title("Save anna", "anna", role: "AXButton") == "Save anna")
        // Lists to choose from and sliders have it too. One of macOS itself may have what is chosen as its name.
        #expect(title("Size Very small", "Very small", role: "AXPopUpButton") == "Size" && title("Small", "Small", role: "AXPopUpButton") == "Small")
        #expect(title("Volume 50", .int(50), role: "AXSlider") == "Volume" && title("Volume 0.50", .double(0.5), role: "AXSlider") == "Volume" && title("Volume", .int(50), role: "AXSlider") == "Volume")
        // Somebody types between the two looks.
        #expect(title("Mail an", "anna", later: "Mail anna") == "Mail")
    }

    @Test func aPasswordDoesNotTellItsLengthAndIsNotAskedFor() {
        for (role, subrole) in [("AXSecureTextField", nil), ("AXTextField", "AXSecureTextField")] {
            var f = AXFacts(role: role, subrole: subrole, title: "Secret ••••"), asked = false
            f.takeContentOutOfTitle { asked = true; return nil }
            #expect(f.title == "Secret" && !asked)
            f.title = "••••"; f.placeholder = "PIN"; f.takeContentOutOfTitle { nil }
            #expect(f.name == "PIN")
        }
    }
}

@Suite struct RefTests {
    private func add(_ t: RefTable<Fake>, _ n: Fake) throws -> String { let (f, i) = try n.describe(); return t.ref(n, f, i) }

    @Test func sameElementKeepsItsRefAndOtherContentGetsANewOne() throws {
        let t = RefTable<Fake>(run: "r"), row = Fake("AXRow", "Anna")
        let first = try add(t, row)
        #expect(first == "er-1"); #expect(try add(t, row) == first)
        row.f.title = "Boris"
        #expect(try add(t, row) == "er-2")
        #expect(throws: ViyError.self) { try t.find(first) }
    }

    @Test func oldRefsMakeRoom() throws {
        let t = RefTable<Fake>(capacity: 10, run: "r"), nodes = (0..<12).map { Fake("AXButton", "\($0)") }
        let refs = try nodes.prefix(11).map { try add(t, $0) }
        _ = try t.find(refs[0])
        _ = try add(t, nodes[11])
        #expect(throws: Never.self) { try t.find(refs[0]) }
        #expect(throws: ViyError.self) { try t.find(refs[1]) }
    }

    @Test func refsOfAnEarlierRunMeanNothing() throws {
        let ref = try add(RefTable<Fake>(run: "a"), Fake("AXButton"))
        #expect { try RefTable<Fake>(run: "b").find(ref) } throws: { ($0 as? ViyError)?.code == .staleRef }
    }
}

@Suite struct ActorTests {
    let refs = RefTable<Fake>(run: "r")
    private func act(_ n: Fake, _ a: ElementAction, _ v: JSONValue? = nil) throws -> ElementActionResult {
        let (f, i) = try n.describe()
        return try act(refs.ref(n, f, i), a, v)
    }
    private func act(_ ref: String, _ a: ElementAction, _ v: JSONValue? = nil) throws -> ElementActionResult {
        var actor = ElementActor(refs: refs); actor.pause = { _ in }
        return try actor.act(.init(ref: ref, action: a, value: v))
    }
    private func code(_ body: () throws -> Void) -> ViyError.Code? { do { try body(); return nil } catch { return (error as? ViyError)?.code } }

    @Test func pressTellsWhatHappened() throws {
        let plain = Fake("AXButton", "OK", actions: ["AXPress"])
        #expect(try act(plain, .press).outcome == .unchanged && plain.performed == ["AXPress"])
        let play = Fake("AXButton", "Play", actions: ["AXPress"]); play.onAct = { $0.f.title = "Pause" }
        let r = try act(play, .press)
        #expect(r.outcome == .changed && r.element?.name == "Pause" && r.element?.ref == "er-2")
        // Still the element the client means.
        #expect(try act("er-2", .press).outcome == .unchanged)
        let close = Fake("AXButton", "Close", actions: ["AXPress"]); close.onAct = { $0.failure = .gone }
        #expect(try act(close, .press) == .init(outcome: .gone))
        #expect(code { _ = try act("er-3", .press) } == .staleRef)
    }

    @Test func menuItemsArePicked() throws {
        let item = Fake("AXMenuItem", "Copy", actions: ["AXCancel", "AXPick"])
        _ = try act(item, .press); #expect(item.performed == ["AXPick"])
    }

    @Test func aModalAnswerThatNeverComesIsUnknownNotAnError() throws {
        let b = Fake("AXButton", "Open…", actions: ["AXPress"]); b.actionFailure = .timeout
        #expect(try act(b, .press).outcome == .unknown && b.performed.count == 1)
    }

    @Test func whatCannotBeDone() throws {
        #expect(code { _ = try act(Fake("AXStaticText", "x"), .press) } == .actionUnsupported)
        #expect(code { _ = try act(Fake("AXStaticText", "x"), .scrollToVisible) } == .actionUnsupported)
        #expect(code { _ = try act(Fake("AXTextField", "x"), .setValue, .string("a")) } == .actionUnsupported)
        let off = Fake("AXButton", "Off", actions: ["AXPress"]); off.f.enabled = false
        #expect(code { _ = try act(off, .press) } == .actionUnsupported && off.performed.isEmpty)
        let field = Fake("AXTextField", "f"); field.settable = true
        #expect(code { _ = try act(field, .setValue) } == .badRequest)
    }

    @Test func aReusedRowIsNotTouched() throws {
        let row = Fake("AXRow", "Draft", actions: ["AXPress"]), (f, i) = try row.describe(), ref = refs.ref(row, f, i)
        row.f.title = "Contract"
        #expect(code { _ = try act(ref, .press) } == .staleRef && row.performed.isEmpty)
        row.f.title = "Draft"; row.failure = .timeout
        #expect(code { _ = try act(ref, .press) } == .timeout && row.performed.isEmpty)
    }

    @Test func valuesAndFocus() throws {
        let field = Fake("AXTextField", "Name", value: .string("a")); field.settable = true
        let r = try act(field, .setValue, .string("b"))
        #expect(r.outcome == .changed && r.element?.value == .string("b"))
        #expect(try act(field, .setValue, .string("b")).outcome == .unchanged)
        #expect(try act(field, .focus).element?.states == ["focused"])
        // As Safari does it: without the focus the value is dropped in silence.
        let web = Fake("AXTextField", "Mail", value: .string("a")); web.settable = true
        web.onAct = { if !$0.f.focused { $0.text = .string("a") } }
        #expect(try act(web, .setValue, .string("b")).element?.value == .string("b"))
        let secret = Fake("AXSecureTextField", "Password"); secret.settable = true
        let s = try act(secret, .setValue, .string("x"))
        #expect(s.outcome == .unknown && s.element?.value == nil && secret.valueReads == 0)
    }
}

@Suite struct WindowMatchTests {
    private func w(_ n: Int, _ x: Double) -> WindowInfo { WindowInfo(id: "w\(n)", app: AppInfo(pid: 1, name: "A"), frame: Rect(x: x, y: 0, width: 100, height: 100), layer: 0) }
    private func c(_ number: UInt32?, _ x: Double) -> WindowMatch.Candidate { .init(number: number, frame: Rect(x: x, y: 0, width: 100, height: 100)) }

    @Test func numbersAreCheckedAgainstTheFrame() {
        #expect(WindowMatch.ids([c(2, 50), c(1, 0)], in: [w(1, 0), w(2, 50)]) == ["w2", "w1"])
        // A wrong number: the frame decides.
        #expect(WindowMatch.ids([c(2, 0)], in: [w(1, 0), w(2, 50)]) == ["w1"])
    }

    @Test func twoAlikeStayUnmatchedUnlessTheirNumbersTell() {
        #expect(WindowMatch.ids([c(nil, 0), c(nil, 0)], in: [w(1, 0), w(2, 0)]) == [nil, nil])
        #expect(WindowMatch.ids([c(nil, 0)], in: [w(1, 0), w(2, 0)]) == [nil])
        #expect(WindowMatch.ids([c(nil, 0), c(nil, 0)], in: [w(1, 0)]) == [nil, nil])
        #expect(WindowMatch.ids([c(2, 0), c(nil, 0)], in: [w(1, 0), w(2, 0)]) == ["w2", "w1"])
        #expect(WindowMatch.ids([c(nil, 7)], in: [w(1, 0)]) == [nil])
    }
}

@Suite struct WindowNewsTests {
    private func w(_ n: Int, _ title: String?) -> WindowInfo { WindowInfo(id: "w\(n)", app: AppInfo(pid: 1, name: "A"), title: title, frame: Rect(x: 0, y: 0, width: 9, height: 9), layer: 0) }

    @Test func onlyAnotherTitleIsNews() {
        var n = WindowNews()
        #expect(n.title(of: w(1, "a"), at: 0) == nil)
        #expect(n.title(of: w(1, "a"), at: 1) == nil)
        #expect(n.title(of: w(1, "b"), at: 1)?.window?.title == "b")
        #expect(n.title(of: w(1, nil), at: 2) == nil)
        n.keep([]); #expect(n.title(of: w(1, "c"), at: 3) == nil)
    }

    @Test func fastTitlesAreThinnedAndTheLastOneIsTold() {
        var n = WindowNews(), told: [String] = []
        _ = n.title(of: w(1, "0"), at: 0)
        for i in 1...10 { if let e = n.title(of: w(1, "\(i)"), at: 1 + Double(i) / 100) { told.append(e.window!.title!) } }
        #expect(told == ["1"] && n.due(at: 1.2).isEmpty)
        #expect(n.due(at: n.deadline!).map { $0.window!.title } == ["10"] && n.deadline == nil)
        // Back to the told title before its turn: nothing to tell.
        _ = n.title(of: w(1, "x"), at: 1.6); _ = n.title(of: w(1, "10"), at: 1.7)
        #expect(n.deadline == nil)
    }

    @Test func focusIsToldOncePerChange() {
        var n = WindowNews()
        #expect(n.focused(w(1, "a"), at: 0) == nil)
        #expect(n.focused(w(1, "a"), at: 0) == nil)
        #expect(n.focused(w(2, "b"), at: 0)?.window?.id == "w2")
        #expect(n.focused(nil, at: 0) == nil)
        #expect(n.focused(w(2, "b"), at: 0)?.type == .windowFocused)
        // The title was told with the focus.
        #expect(n.title(of: w(2, "c"), at: 1)?.window?.title == "c")
    }

    @Test func aChangeOfAnUnknownWindowIsNewsWhenTheApplicationSaysSo() {
        var n = WindowNews()
        #expect(n.title(of: w(1, "a"), at: 0, changed: true)?.window?.title == "a")
        #expect(n.title(of: w(1, "a"), at: 1, changed: true) == nil)
    }
}

@Test func onceForEveryProcessUnlessItFailed() {
    let once = OncePerProcess()
    #expect(once.run(1) { false } == false)
    #expect(once.run(1) { true } == true)
    #expect(once.run(1) { true } == nil)
    #expect(once.run(2) { true } == true)
    once.forget(1)
    #expect(once.run(1) { true } == true)
}
