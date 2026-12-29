import Testing
import ViyProtocol

@Suite struct LabelTests {
    private func e(_ depth: Int, _ role: String, _ name: String? = nil, _ text: String? = nil, actions: [String] = [], at f: (Double, Double, Double, Double)) -> ElementInfo {
        ElementInfo(ref: "", depth: depth, role: role, name: name, value: text.map { .string($0) }, actions: actions, frame: Rect(x: f.0, y: f.1, width: f.2, height: f.3))
    }
    private let window = ElementInfo(ref: "", depth: 0, role: "Window", name: "W", frame: Rect(x: 0, y: 0, width: 1000, height: 800))
    /// Labels of the controls, in their order.
    private func labels(_ all: ElementInfo...) -> [String?] {
        ([window] + all).labelled().filter { ["CheckBox", "RadioButton", "PopUpButton", "TextField", "Button"].contains($0.role) }.map(\.label)
    }

    @Test func theTextRightAfterACheckbox() {
        #expect(labels(e(1, "CheckBox", at: (20, 100, 16, 16)), e(1, "StaticText", nil, "Allow DNS", at: (42, 100, 80, 16)),
                       e(1, "CheckBox", at: (20, 130, 16, 16)), e(1, "StaticText", nil, "Block Mode", at: (42, 130, 80, 16))) == ["Allow DNS", "Block Mode"])
        // Two pairs on one line: each has its own.
        #expect(labels(e(1, "RadioButton", at: (20, 100, 16, 16)), e(1, "StaticText", nil, "A", at: (40, 100, 10, 16)), e(1, "RadioButton", at: (60, 100, 16, 16)), e(1, "StaticText", nil, "B", at: (80, 100, 10, 16))) == ["A", "B"])
    }

    @Test func aSwitchAtTheEndOfItsLine() {
        // The sheet of system extensions in macOS 27: a title, a smaller text under it, and the switch far to the right.
        #expect(labels(e(1, "Sheet", at: (405, 147, 470, 465)), e(2, "ScrollArea", at: (405, 147, 470, 400)), e(3, "StaticText", nil, "Endpoint security extensions can help", at: (477, 198, 368, 50)),
                       e(3, "StaticText", nil, "LuLu", at: (477, 278, 30, 19)), e(3, "StaticText", nil, "com.example", at: (477, 299, 26, 16)), e(3, "CheckBox", at: (786, 289, 36, 16)), e(3, "MenuButton", "More", at: (831, 290, 13, 13))) == ["LuLu"])
    }

    @Test func aSwitchOfMacOS13IsAButtonWithAValue() {
        var toggle = e(1, "Button", at: (820, 215, 42, 24)); toggle.value = .int(0)
        let text = e(1, "StaticText", nil, "Learning Mode", at: (400, 218, 110, 18))
        #expect(labels(text, toggle) == ["Learning Mode"])
        #expect(labels(text, e(1, "Button", at: (820, 215, 42, 24))) == [nil])
    }

    @Test func fieldsAndPopUpsHaveItBefore() {
        #expect(labels(e(1, "StaticText", nil, "Port:", at: (20, 100, 60, 16)), e(1, "TextField", nil, "443", actions: ["set_value"], at: (90, 98, 100, 22)), e(1, "StaticText", nil, "TCP only", at: (200, 100, 60, 16)),
                       e(1, "StaticText", nil, "Scope", at: (20, 140, 60, 16)), e(1, "PopUpButton", nil, "Process", at: (90, 138, 100, 22))) == ["Port:", "Scope"])
        // A text above is not on the line.
        #expect(labels(e(1, "StaticText", nil, "Rule Scope:", at: (332, 596, 162, 17)), e(1, "PopUpButton", nil, "Process", at: (329, 618, 163, 26))) == [nil])
    }

    @Test func nothingWhereItIsNotClear() {
        // The three buttons of an alert of LuLu: only another button is on their line.
        #expect(labels(e(1, "CheckBox", at: (335, 516, 31, 31)), e(1, "StaticText", nil, "Details & Options", at: (350, 565, 294, 17)), e(1, "CheckBox", at: (375, 514, 34, 34)), e(1, "CheckBox", at: (417, 518, 28, 26)),
                       e(1, "Button", "Block", at: (646, 514, 137, 34)), e(1, "StaticText", nil, "LuLu Alert", at: (324, 383, 71, 18))) == [nil, nil, nil, nil])
        // Between two texts.
        #expect(labels(e(1, "StaticText", nil, "Off", at: (20, 100, 20, 16)), e(1, "CheckBox", at: (44, 100, 30, 16)), e(1, "StaticText", nil, "On", at: (78, 100, 20, 16))) == [nil])
        #expect(labels(e(1, "StaticText", nil, "Left", at: (20, 100, 20, 16)), e(1, "CheckBox", at: (200, 100, 30, 16)), e(1, "StaticText", nil, "Right", at: (400, 100, 20, 16))) == [nil])
        // The text belongs to the checkbox before it.
        #expect(labels(e(1, "CheckBox", at: (20, 100, 16, 16)), e(1, "StaticText", nil, "Block list", at: (42, 100, 80, 16)), e(1, "TextField", actions: ["set_value"], at: (130, 98, 100, 22))) == ["Block list", nil])
        // In another part of the window.
        #expect(labels(e(1, "ScrollArea", at: (0, 0, 200, 800)), e(2, "StaticText", nil, "Sidebar", at: (20, 100, 80, 16)), e(1, "ScrollArea", at: (200, 0, 800, 800)), e(2, "CheckBox", at: (220, 100, 16, 16))) == [nil])
    }

    @Test func rowsKeepToThemselves() {
        func row(_ y: Double, _ t: String) -> [ElementInfo] {
            [e(2, "Row", at: (0, y, 400, 20)), e(3, "Cell", at: (0, y, 40, 20)), e(4, "CheckBox", at: (10, y + 2, 16, 16)), e(3, "Cell", at: (40, y, 300, 20)), e(4, "TextField", nil, t, at: (60, y + 2, 200, 16))]
        }
        let all = ([window, e(1, "Table", at: (0, 0, 400, 400))] + row(0, "curl") + row(20, "nc")).labelled()
        // 34 points between them: too far for a text after its checkbox.
        #expect(all.filter { $0.role == "CheckBox" }.map(\.label) == [nil, nil] && all.filter { $0.role == "TextField" }.allSatisfy { $0.label == nil })
    }

    @Test func aNameIsEnoughAndALabelStays() {
        var known = e(1, "CheckBox", at: (20, 130, 16, 16)); known.label = "From Accessibility"
        let all = [window, e(1, "CheckBox", "Named", at: (20, 100, 16, 16)), e(1, "StaticText", nil, "Beside", at: (42, 100, 80, 16)), known, e(1, "StaticText", nil, "Beside", at: (42, 130, 80, 16))]
        #expect(all.labelled() == all)
        var list = ElementList(elements: []); list.floating = [ElementList(elements: [window, e(1, "CheckBox", at: (20, 100, 16, 16)), e(1, "StaticText", nil, "Up", at: (42, 100, 80, 16))])]
        #expect(list.labelled().all[1].label == "Up")
    }
}
