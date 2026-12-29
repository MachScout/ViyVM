import Testing
import ViyCore
import ViyProtocol

private func e(_ depth: Int, _ role: String, _ name: String? = nil, id: String? = nil, value: JSONValue? = nil, states: [String] = [], actions: [String] = ["press"], at f: (Double, Double, Double, Double)? = (100, 100, 40, 20), ref: String = "") -> ElementInfo {
    ElementInfo(ref: ref.isEmpty ? "r-\(role)-\(name ?? id ?? value?.string ?? "")" : ref, depth: depth, role: role, name: name, identifier: id, value: value, states: states, actions: actions, frame: f.map { Rect(x: $0.0, y: $0.1, width: $0.2, height: $0.3) })
}

@Suite struct TargetTests {
    let tree = ElementTree([e(0, "Window", "Rules", at: (0, 0, 500, 500)), e(1, "Button", " Block"), e(1, "Button", "Blocked list"), e(1, "Button", "Rules"), e(2, "StaticText", value: .string("Rules"), actions: []),
                            e(1, "StaticText", value: .string("Allow DNS"), actions: []), e(1, "CheckBox", id: "dns", value: .int(1)), e(1, "TextField", "Search", value: .string("abc")),
                            e(0, "Menu", "Rules"), e(1, "MenuItem", "Show Rules"), e(1, "MenuItem", "Quit", at: (0, 800, 0, 0)), e(1, "Row", "Sidebar", actions: []), e(2, "Button", "Sidebar")])
    private func names(_ t: ElementTarget) -> [String] { t.matches(in: tree).map { tree.elements[$0].ref } }

    @Test func theWholeNameComesBeforeAPart() {
        #expect(names(.init(name: "block")) == ["r-Button- Block"])
        #expect(names(.init(name: "bloc")) == ["r-Button- Block", "r-Button-Blocked list"])
        #expect(names(.init(name: "show")) == ["r-MenuItem-Show Rules"])
    }
    @Test func aButtonAndItsLabelAreOne() {
        #expect(names(.init(name: "Rules")) == ["r-Button-Rules"])
        #expect(names(.init(role: "Window", name: "Rules")) == ["r-Window-Rules"])
        #expect(names(.init(name: "Sidebar")) == ["r-Button-Sidebar"])
    }
    @Test func labelsCountByTheirText() { #expect(names(.init(name: "Allow DNS")) == ["r-StaticText-Allow DNS"]) }
    @Test func otherMarks() {
        #expect(names(.init(id: "dns")) == ["r-CheckBox-dns"] && names(.init(role: "AXCheckBox")) == ["r-CheckBox-dns"] && names(.init(role: "checkbox", value: "1")) == ["r-CheckBox-dns"])
        #expect(names(.init(value: "ABC")) == ["r-TextField-Search"] && names(.init(ref: "r-MenuItem-Quit")) == ["r-MenuItem-Quit"])
        // An item of a closed menu can't be clicked.
        #expect(names(.init(name: "Quit")).isEmpty)
    }
    @Test func accessibilityNeedsNoPlace() {
        #expect(ElementTarget(name: "quit").matches(in: tree, placed: false).map { tree.elements[$0].ref } == ["r-MenuItem-Quit"])
        #expect(ElementTarget(role: "MenuItem").matches(in: tree, placed: false).count == 2 && names(.init(role: "MenuItem")).count == 1)
    }
}

@Suite struct SpellingTests {
    private func e(_ depth: Int, _ role: String, _ name: String? = nil, value: JSONValue? = nil, at f: (Double, Double, Double, Double) = (100, 100, 40, 20), ref: String) -> ElementInfo {
        ElementInfo(ref: ref, depth: depth, role: role, name: name, value: value, actions: role == "StaticText" ? [] : ["press"], frame: Rect(x: f.0, y: f.1, width: f.2, height: f.3))
    }
    private func refs(_ name: String, _ all: ElementInfo...) -> [String] { ElementTarget(name: name).matches(in: ElementTree(all)).map { all[$0].ref } }

    @Test func theExactSpellingWins() {
        let two = [e(0, "Button", "Cancel", ref: "big"), e(0, "Button", "cancel", ref: "small")]
        #expect(refs("Cancel", two[0], two[1]) == ["big"] && refs("cancel", two[0], two[1]) == ["small"])
        // Neither is spelled so: both fit.
        #expect(refs("CANCEL", two[0], two[1]) == ["big", "small"])
        #expect(refs("add", e(0, "Button", "Add", ref: "a")) == ["a"])
        // Of parts the spelling tells nothing.
        #expect(refs("all", e(0, "Button", "Select All", ref: "a"), e(0, "Button", "Install", ref: "b")) == ["a", "b"])
        #expect(refs("open", e(0, "Button", "Open Recent", ref: "a"), e(0, "Button", "Reopen", ref: "b")) == ["a", "b"])
        // The whole name in another case still comes before an exact part.
        #expect(refs("Add", e(0, "Button", "add", ref: "a"), e(0, "Button", "Add Rule", ref: "b")) == ["a"])
        #expect(refs("Once", e(0, "StaticText", value: .string("once"), ref: "a"), e(0, "StaticText", value: .string("Once"), ref: "b")) == ["b"])
    }
}

@Suite struct HomeTests {
    @Test func aStrangeDepthMakesNoLongLine() {
        for d in [Int.max, Int.min] { #expect(ElementInfo(ref: "r", depth: d, role: "Button").line.count < 300) }
    }

    private func home(_ window: ElementInfo, _ windows: [WindowInfo]) -> String { ElementTree([window, ElementInfo(ref: "b", depth: 1, role: "Button")]).home(1, windows) }

    @Test func withoutTheWindowListThePlaceTells() {
        let own = ElementInfo(ref: "r1", depth: 0, role: "Window", name: "LuLu Alert", frame: Rect(x: 306, y: 376, width: 668, height: 216))
        #expect(home(own, []) == " in Window \"LuLu Alert\" at 306,376 668×216" && ElementTree([own]).home(0, []) == "")
        // Two in the same place with the same title can't be told apart by the list.
        let w = WindowInfo(id: "w1", app: AppInfo(pid: 9, name: "LuLu"), title: "LuLu Alert", frame: own.frame!, layer: 101); var v = w; v.id = "w2"
        #expect(home(own, [w, v]).hasPrefix(" in Window"))
    }
}

@Suite struct LabelledTargetTests {
    private func e(_ depth: Int, _ role: String, _ name: String? = nil, value: JSONValue? = nil, ref: String, at f: (Double, Double, Double, Double)) -> ElementInfo {
        ElementInfo(ref: ref, depth: depth, role: role, name: name, value: value, actions: role == "StaticText" ? [] : ["press"], frame: Rect(x: f.0, y: f.1, width: f.2, height: f.3))
    }
    private var settings: [ElementInfo] {
        [e(0, "Window", "Settings", ref: "w", at: (0, 40, 600, 400)), e(1, "CheckBox", value: .int(1), ref: "dns", at: (20, 100, 16, 16)), e(1, "StaticText", value: .string("Allow DNS:"), ref: "dns text", at: (42, 100, 80, 16)),
         e(1, "CheckBox", value: .int(0), ref: "sim", at: (20, 130, 16, 16)), e(1, "StaticText", value: .string("Allow Simulator"), ref: "sim text", at: (42, 130, 80, 16))]
    }

    @Test func aTextFindsItsControl() {
        let all = settings.labelled(), tree = ElementTree(all)
        func refs(_ t: ElementTarget) -> [String] { t.matches(in: tree).map { all[$0].ref } }
        #expect(refs(.init(name: "allow dns")) == ["dns"] && refs(.init(role: "CheckBox", name: "Allow DNS:")) == ["dns"] && refs(.init(name: "Simulator")) == ["sim"])
        #expect(refs(.init(role: "StaticText", name: "Allow Simulator")) == ["sim text"])
        // A name comes first.
        let more = all + [e(1, "Button", "Allow DNS", ref: "button", at: (300, 100, 90, 20))]
        #expect(ElementTarget(name: "Allow DNS").matches(in: ElementTree(more)).map { more[$0].ref } == ["button"])
    }
}

/// As the rules of LuLu: a row for the program, one for each of its rules, and the same button in all of them.
@Suite struct RowTests {
    private func row(_ n: Int, _ texts: String..., button: String = "list") -> [ElementInfo] {
        [e(2, "Row", actions: [], ref: "r\(n)"), e(3, "Cell", actions: [])] + texts.map { e(4, "StaticText", value: .string($0), actions: [], ref: "t\(n)-\($0)") } + [e(3, "Cell", actions: []), e(4, "Image", "Allowed", actions: []), e(4, "Button", button, ref: "b\(n)")]
    }
    private var all: [ElementInfo] {
        [e(0, "Window", "Rules", at: (0, 0, 900, 600)), e(1, "Outline", actions: [])] + row(1, "curl", "com.apple.curl (signer: Apple)") + row(2, "any address:any port", "Allow") + row(3, "curl-b", "/tmp/curl-b") + row(4, "any address:any port", "Block")
            + [e(1, "Button", "list", ref: "outside"), e(1, "PopUpButton", id: "view", value: .string("All Rules"), ref: "view")]
    }
    private func refs(_ t: ElementTarget, parts: Bool = true) -> [String] { let tree = ElementTree(all); return t.matches(in: tree, parts: parts).map { tree.elements[$0].ref } }

    @Test func aRowTellsEqualButtonsApart() {
        #expect(refs(.init(name: "list", row: "curl")) == ["b1"] && refs(.init(role: "Button", row: "CURL")) == ["b1"] && refs(.init(name: "list", row: "curl-b")) == ["b3"])
        #expect(refs(.init(name: "list")).count == 5)
        // A part of a text counts when no row has it as a whole, and later than a whole one.
        #expect(refs(.init(name: "list", row: "signer")) == ["b1"] && refs(.init(name: "list", row: "signer"), parts: false) == [] && refs(.init(name: "list", row: "/tmp")) == ["b3"])
        #expect(refs(.init(name: "list", row: "any address:any port")) == ["b2", "b4"] && refs(.init(name: "list", row: "Block")) == ["b4"])
        // The row is chosen first: another one that has the element is not taken for it.
        #expect(refs(.init(name: "list", row: "wget")) == [] && refs(.init(role: "CheckBox", row: "curl")) == [])
        #expect(ElementTarget(name: "Delete", row: "curl").matches(in: ElementTree(row(1, "curl") + row(3, "curl-b", button: "Delete"))) == [])
    }
    @Test func aloneItIsTheRowItself() {
        #expect(refs(.init(row: "curl")) == ["r1"] && refs(.init(role: "Row", row: "curl")) == ["r1"] && refs(.init(row: "curl", scope: .screen)) == ["r1"])
        #expect(!ElementTarget(row: "curl").isEmpty && ElementTarget(row: "curl").words == "the row \"curl\"" && ElementTarget(role: "Button", name: "list", row: "curl").words == "Button \"list\" in the row \"curl\"")
    }
    @Test func ofRowsInRowsTheInnerOneIsMeant() {
        let tree = ElementTree([e(0, "Row", ref: "outer"), e(1, "Table"), e(2, "Row", ref: "inner"), e(3, "StaticText", value: .string("curl")), e(3, "Button", "list", ref: "in"), e(1, "Button", "list", ref: "out")])
        #expect(ElementTarget(name: "list", row: "curl").matches(in: tree).map { tree.elements[$0].ref } == ["in"])
    }

    @Test func theErrorTellsWhatIsThere() {
        let tree = ElementTree(all)
        let none = ElementTarget(name: "list", row: "wget").missing(in: tree), other = ElementTarget(name: "Delete", row: "curl").missing(in: tree), value = ElementTarget(role: "PopUpButton", value: "Blocked").missing(in: tree)
        #expect(none.why.contains("no row") && none.hint?.contains("scroll or filter") == true && other.hint == nil && none.near == ["Row with \"curl\"", "Row with \"any address:any port\"", "Row with \"curl-b\"", "Row with \"any address:any port\""])
        #expect(other.why.contains("the row is there") && other.near == ["StaticText = \"curl\"", "StaticText = \"com.apple.curl (signer: Apple)\"", "Image \"Allowed\"", "Button \"list\""])
        // An element without a name is known by its value.
        #expect(value.near == ["PopUpButton #view = \"All Rules\""] && ElementTarget(id: "v").missing(in: tree).near.last == "PopUpButton #view = \"All Rules\"")
        #expect(ElementTarget(name: "x").missing(in: tree).near.allSatisfy { $0 == "Button \"list\"" })
        // Of several that fit each is told with its row.
        let told = tree.told(ElementTarget(name: "list").matches(in: tree), [])
        #expect(told.contains("in the row \"curl\" in Window") && told.contains("in the row \"curl-b\" in Window") && told.split(separator: "\n").last?.contains("in the row") == false)
    }
}

/// A menu with 60 items at the upper edge of the screen, as macOS 14 tells it.
@Suite struct LongMenuTests {
    private func tree(first y: Double, count: Int = 60, menu: (Double, Double) = (6, 591)) -> ElementTree {
        ElementTree([e(0, "Window", at: (200, 90, 880, 450)), e(1, "PopUpButton", at: (720, 130, 140, 24)), e(2, "Menu", at: (707, menu.0, 140, menu.1))] + (0..<count).map { e(3, "MenuItem", "\($0 + 1)", at: (707, y + Double($0) * 22, 140, 22)) })
    }
    private func hidden(_ t: ElementTree, _ item: Int) -> Double? { t.hiddenInMenu(item + 2)?.by }

    @Test func whatIsBeyondTheEdgeOrBehindTheArrowIsHidden() throws {
        let t = tree(first: -728)
        // The arrow at the top leaves 30 to 597, with the middle at 313.5.
        #expect(hidden(t, 3) == -986.5 && hidden(t, 34) == -304.5 && hidden(t, 35) == -282.5 && hidden(t, 36) == nil && hidden(t, 60) == nil)
        let at = try #require(t.hiddenInMenu(3 + 2)); #expect(at.x == 777 && at.y == 313.5)
        // Now it goes on below.
        let down = tree(first: 11, menu: (6, 719))
        #expect(hidden(down, 1) == nil && hidden(down, 31) == nil && hidden(down, 32) != nil && hidden(down, 60) ?? 0 > 0)
    }
    @Test func aMenuThatFitsHidesNothing() {
        let t = tree(first: 11, count: 5, menu: (6, 120))
        #expect((1...5).allSatisfy { hidden(t, $0) == nil })
        // Without a frame of the menu nobody can tell, and other things are in no menu.
        #expect(hidden(tree(first: -728, menu: (6, 0)), 3) == nil && t.hiddenInMenu(1) == nil)
    }
    @Test func theItemOfAnOpenSubmenuIsMeasuredByItsOwnMenu() {
        let t = ElementTree([e(0, "Menu", at: (0, 24, 100, 100)), e(1, "MenuItem", "Rules", at: (0, 30, 100, 22)), e(2, "Menu", at: (100, 24, 100, 300)), e(3, "MenuItem", "Show", at: (100, 200, 100, 22))])
        #expect(t.hiddenInMenu(3) == nil && t.hiddenInMenu(1) == nil)
    }
}
