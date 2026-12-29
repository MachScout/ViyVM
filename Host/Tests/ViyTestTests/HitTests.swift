import Testing
import ViyCore
import ViyProtocol
@testable import ViyTest

/// The journal says how to find an element, and the library has to find the same one by it.
@Suite struct HitTests {
    private let app = AppInfo(pid: 5, name: "TextEdit", bundleID: "com.apple.TextEdit")

    /// As `SwiftTest` writes a place, but without the text.
    private func steps(_ p: TestPlace) -> [Criteria] {
        var out: [Criteria] = []
        if let w = p.window {
            if let text = w.text { out.append(Criteria(role: .window, holds: .part(text))) } else { out.append(Criteria(role: .window, id: w.id, name: w.id == nil ? w.title.map { .whole($0) } : nil, index: w.several ? 0 : nil)) }
        }
        if let row = p.row { out.append(Criteria(role: .row, holds: .whole(row))) }
        if p.role != "Row" || p.row == nil { out.append(Criteria(role: p.role.map(Role.init(rawValue:)), id: p.id, name: p.name.map { .whole($0) }, index: p.index)) }
        return out
    }

    private func check(_ all: [ElementInfo], _ windows: [WindowInfo] = []) {
        var list = ElementList(elements: all.enumerated().map { var e = $0.element; e.ref = "e-\($0.offset)"; return e }.labelled())
        list.app = app
        let tree = Tree(list.all)
        for (i, e) in list.elements.enumerated() where !e.isWindow {
            guard let hit = list.hit(ref: e.ref, windows) else { Issue.record("nothing for \(e.line)"); continue }
            #expect(tree.find(steps(TestPlace(hit))) == .one(i), "\(e.line) by \(hit)")
        }
    }

    @Test func eachElementIsFoundByItsMarks() {
        check([
            e(0, "Window", "Notes", id: "main"), e(1, "Group", id: "form"), e(2, "TextField", "E-mail", id: "email", actions: ["set_value"]), e(2, "Button", "Save", id: "save"), e(1, "Button", "Save", id: "other"),
            e(1, "Button", "Close"), e(1, "Button", "More"), e(1, "Button", "More"), e(1, "Button"), e(1, "Slider"), e(1, "StaticText", value: .string("Ready")), e(1, "StaticText", value: .string("Ready")),
            e(1, "CheckBox", at: Rect(x: 10, y: 200, width: 14, height: 14)), e(1, "StaticText", value: .string("Remember"), at: Rect(x: 30, y: 200, width: 60, height: 14)), e(1, "TextArea", id: "same"), e(1, "TextArea", id: "same"),
            e(0, "Window", "Other"), e(1, "Button", "Close"), e(1, "Button", "Save", id: "save"),
        ])
    }

    @Test func aRowTellsItsButtons() {
        check([
            e(0, "Window", "List"), e(1, "Table"),
            e(2, "Row"), e(3, "StaticText", value: .string("curl")), e(3, "Button", "Delete"), e(3, "Button", "Edit"), e(3, "Image"), e(3, "Image"),
            e(2, "Row"), e(3, "StaticText", value: .string("nc")), e(3, "Button", "Delete"), e(3, "Button", "Edit"),
            e(2, "Row"), e(3, "StaticText", value: .string("nc")), e(3, "Button", "Delete"),
        ])
    }

    @Test func aWindowWithoutATitleIsKnownByAText() {
        check([e(0, "Window"), e(1, "StaticText", value: .string("Do you want to keep it?")), e(1, "Button", "Keep"), e(0, "Window", "Doc"), e(1, "Button", "Keep")])
        let same = WindowInfo(id: "w1", app: app, title: "Untitled", frame: Rect(x: 10, y: 10, width: 20, height: 20), layer: 0)
        var second = same; second.id = "w2"
        check([e(0, "Window", "Untitled"), e(1, "TextArea"), e(1, "Button", "Close")], [same, second])
    }

    @Test func aClickMeansTheControlUnderIt() {
        let all = [e(0, "Window", "W", at: Rect(x: 0, y: 40, width: 500, height: 500), ref: "w"), e(1, "Button", "Save", at: Rect(x: 10, y: 60, width: 80, height: 20), ref: "save"), e(2, "StaticText", value: .string("Save"), at: Rect(x: 20, y: 62, width: 40, height: 14), ref: "t"),
                   e(1, "Row", at: Rect(x: 10, y: 100, width: 300, height: 20), ref: "row"), e(2, "StaticText", value: .string("curl"), at: Rect(x: 10, y: 100, width: 50, height: 20), ref: "cell"),
                   e(1, "Slider", at: Rect(x: 10, y: 200, width: 300, height: 20), ref: "slider"), e(1, "Group", "Canvas", at: Rect(x: 10, y: 250, width: 300, height: 200), ref: "canvas")]
        let window = WindowInfo(id: "w1", app: app, title: "W", frame: Rect(x: 0, y: 40, width: 500, height: 500), layer: 0)
        func at(_ x: Double, _ y: Double) -> JournalHit? { ElementList(elements: all, app: app).hit(at: (x, y), [window]) }
        #expect(at(30, 70)?.role == "Button" && at(30, 70)?.app == "com.apple.TextEdit" && at(30, 70)?.window?.title == "W")
        #expect(at(20, 110)?.role == "Row" && at(20, 110)?.row == "curl")
        // Where it matters which place of it was clicked, the coordinates stay.
        #expect(at(100, 210) == nil && at(100, 300) == nil && at(700, 700) == nil)
    }

    @Test func aValueOfAnAccountIsNoMark() {
        let list = ElementList(elements: [e(0, "Window", "W"), e(1, "Button", "hunter-22", ref: "b")], app: app)
        let hit = list.hit(ref: "b", []) { $0.contains("hunter-22") }
        #expect(hit?.name == nil && hit?.way == .role)
    }
}
