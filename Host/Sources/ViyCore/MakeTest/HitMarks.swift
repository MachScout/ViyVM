import Foundation
import ViyProtocol

/// How an element is told from the others, for a test that looks for it again. `ViyTest` searches by the same rules; a unit test holds them together.
extension ElementTree {
    /// Everything in `home` with this role, identifier and name. The text beside a control counts when nothing has the name itself.
    public func like(role: String, id: String? = nil, name: String? = nil, in home: Int? = nil) -> [Int] {
        let there = inside(home).filter { i in
            let e = elements[i]
            return (role == "Window" ? e.isWindow : e.role == role || e.subrole == role) && (id == nil || e.identifier == id)
        }
        guard let name else { return there }
        let named = there.filter { elements[$0].name == name || elements[$0].role == "StaticText" && elements[$0].value?.string == name }
        return named.isEmpty ? there.filter { elements[$0].label == name } : named
    }

    /// The rows in which something has this whole text as its name or value; of rows in rows the inner one.
    private func rows(holding text: String, in home: Int?) -> [Int] {
        let found = like(role: "Row", in: home).filter { r in ([r] + inside(r)).contains { elements[$0].name == text || elements[$0].value?.string == text } }
        return found.filter { r in !found.contains { $0 != r && inside(r).contains($0) } }
    }

    /// `hides` says of a text that it has the value of an account in it.
    fileprivate func mark(_ i: Int, in home: Int?, _ hides: @escaping (String) -> Bool) -> JournalHit {
        func open(_ s: String?) -> String? { s.flatMap { $0.isEmpty || $0.count > 80 || hides($0) ? nil : $0 } }
        let e = elements[i], role = e.subrole == "SecureTextField" ? "SecureTextField" : e.isWindow ? "Window" : e.role
        // Those that macOS makes up are others in another version, and the library refuses them.
        let id = open(e.identifier).flatMap { $0.hasPrefix("_NS:") ? nil : $0 }, name = open(e.name) ?? open(e.label) ?? (e.role == "StaticText" ? open(e.value?.string) : nil)
        var out = JournalHit(action: 1, role: role, id: id, name: name, way: .place)
        if let id, like(role: role, id: id, in: home) == [i] { out.way = .id; return out }
        if name != nil, like(role: role, name: name, in: home) == [i] { out.way = .name; return out }
        if let r = e.role == "Row" ? i : elements[..<i].indices.last(where: { elements[$0].role == "Row" && inside($0).contains(i) }),
           let text = ([r] + inside(r)).filter({ $0 != i || r == i }).lazy.flatMap({ [elements[$0].value?.string, elements[$0].name] }).compactMap(open).first(where: { rows(holding: $0, in: home) == [r] }) {
            out.row = text; out.way = .row
            if r == i { return out }
            let named = like(role: role, name: name, in: r), same = like(role: role, in: r)
            if named != [i], same != [i] { out.way = .place; out.index = named.firstIndex(of: i) }
            return out
        }
        let same = like(role: role, in: home)
        if same == [i] { out.way = .role; return out }
        out.index = (name == nil ? same : like(role: role, name: name, in: home)).firstIndex(of: i)
        return out
    }

    /// What a person means by a click at this place: the control there, or else the row or the text. Nil for a part of something large, such as a canvas or a slider, where the place itself matters.
    fileprivate func meant(at p: (x: Double, y: Double), among part: Range<Int>, _ windows: [WindowInfo]) -> Int? {
        let there = part.filter { i in
            guard elements[i].frame?.contains(p) == true else { return false }
            let around = around(i), from = around.lastIndex { ["Menu", "Popover", "Sheet"].contains($0.role) } ?? around.startIndex
            guard around[from...].allSatisfy({ $0.role != "ScrollArea" && !$0.isWindow || $0.frame?.contains(p) != false }) else { return false }
            if case .window = elements[i].cover(at: p, in: around, windows) { return false }
            return true
        }
        func isLabel(_ e: ElementInfo) -> Bool { e.role == "StaticText" || e.role == "TextField" && !e.actions.contains(ElementAction.setValue.rawValue) }
        func isControl(_ e: ElementInfo) -> Bool {
            !e.isWindow && !isLabel(e) && !["Row", "Cell", "Column", "Table", "Outline", "List", "ScrollArea", "Menu", "MenuBar"].contains(e.role)
                && (Self.controls.contains(e.role) || e.actions.contains(ElementAction.press.rawValue))
        }
        if let last = there.last, Self.places.contains(elements[last].role) { return nil }
        if let i = there.last(where: { isControl(elements[$0]) }) { return i }
        if let i = there.last(where: { elements[$0].role == "Row" }) { return i }
        if let i = there.last(where: { isLabel(elements[$0]) }) { return i }
        return there.last { i in
            let e = elements[i]
            return ["Image", "Group"].contains(e.role) && (e.identifier ?? e.name)?.isEmpty == false && e.frame!.width <= Self.small && e.frame!.height <= Self.small
        }
    }
    private static let controls: Set = ["Button", "CheckBox", "RadioButton", "PopUpButton", "MenuButton", "MenuItem", "MenuBarItem", "TextField", "TextArea", "ComboBox", "Link", "DisclosureTriangle"]
    private static let places: Set = ["Slider", "ScrollBar", "Incrementor", "ValueIndicator", "Splitter"]
    /// Points. In something larger it matters where the click went.
    private static let small = 120.0
}

extension ElementList {
    private var parts: [ElementList] { [self] + (floating ?? []) }

    /// The element with this ref, as a journal keeps it.
    public func hit(ref: String, _ windows: [WindowInfo], hides: @escaping (String) -> Bool = { _ in false }) -> JournalHit? {
        all.firstIndex { $0.ref == ref }.map { hit($0, windows, hides) }
    }

    /// The element that a click at this place is meant for. `windows` are front to back.
    public func hit(at p: (x: Double, y: Double), _ windows: [WindowInfo], hides: @escaping (String) -> Bool = { _ in false }) -> JournalHit? {
        let tree = ElementTree(all), top = windows.first { $0.onScreen != false && $0.overlay != true && $0.frame.contains(p) }
        var from = 0
        for part in parts {
            let range = from..<from + part.elements.count
            from = range.upperBound
            // Whose window it is not lies under another one.
            if let top, let own = part.window, own.id != top.id { continue }
            if let i = tree.meant(at: p, among: range, windows) { return hit(i, windows, hides) }
        }
        return nil
    }

    private func hit(_ i: Int, _ windows: [WindowInfo], _ hides: @escaping (String) -> Bool) -> JournalHit {
        let tree = ElementTree(all), e = tree.elements[i], around = tree.around(i)
        let home = e.isWindow && !around.contains(where: \.isWindow) ? i : tree.elements[..<i].indices.first { tree.elements[$0].isWindow && tree.inside($0).contains(i) }
        var out = tree.mark(i, in: home == i ? nil : home, hides), from = 0
        let part = parts.first { from += $0.elements.count; return i < from }
        // A list of the whole screen does not say whose an element is; its window does.
        let owner = part?.window?.app ?? part?.app ?? home.flatMap { h in windows.first { w in tree.elements[h].frame.map { w.frame.isAbout($0) } == true && (w.title ?? "") == (tree.elements[h].name ?? "") }?.app }
        out.app = owner?.bundleID; out.appName = owner?.name
        if ["TextField", "TextArea", "ComboBox"].contains(e.role) { out.filled = e.value?.string?.isEmpty == false ? true : nil }
        if !truncated.isEmpty || !unresponsive.isEmpty { out.partly = true }
        guard let home else { return out }

        func open(_ s: String?) -> String? { s.flatMap { $0.isEmpty || hides($0) ? nil : $0 } }
        let w = tree.elements[home], id = open(w.identifier), title = open(w.name), own = windows.filter { owner == nil || $0.app.pid == owner!.pid }
        var window = JournalHit.Window()
        if let id, own.filter({ $0.identifier == id }).count < 2 { window.id = id; window.title = title } else if let title {
            window.title = title
            if own.filter({ $0.title == title }).count > 1 { window.several = true }
        } else if let id { window.id = id; window.several = true } else {
            window.text = tree.inside(home).lazy.filter { tree.elements[$0].role == "StaticText" }.compactMap { open(tree.elements[$0].value?.string ?? tree.elements[$0].name) }.first { $0.count >= 4 }.map(Self.beginning)
        }
        if (around + [e]).contains(where: { $0.isWindow && ["open-panel", "save-panel"].contains($0.identifier) }) { window.panel = true }
        out.window = window
        return out
    }

    /// Whole words of the first line, not more than a person would write into a test.
    private static func beginning(_ s: String) -> String {
        let line = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s
        guard line.count > 60 else { return line }
        let cut = line.prefix(60)
        return String(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)])
    }
}

extension Rect {
    fileprivate func isAbout(_ o: Rect) -> Bool { abs(x - o.x) <= 2 && abs(y - o.y) <= 2 && abs(width - o.width) <= 2 && abs(height - o.height) <= 2 }
}
