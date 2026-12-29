import Foundation
import ViyProtocol

/// The rules by which a click and `viy act` choose an element.
extension ElementTarget {
    public var isEmpty: Bool { [ref, role, name, value, id, row].allSatisfy { $0 == nil } }
    private var isRowAlone: Bool { [role, name, value, id].allSatisfy { $0 == nil } }

    /// `Button "Save" #save`, `Button "list" in the row "curl"`, `the row "curl"`
    public var words: String {
        var out = [ref, role, name.map { "\"\($0)\"" }, id.map { "#\($0)" }, value.map { "= \"\($0)\"" }].compactMap { $0 }.joined(separator: " ")
        if let row { out += (out.isEmpty ? "the row" : " in the row") + " \"\(row)\"" }
        if let scope { out += " in \(scope.rawValue)" }
        return out
    }

    private static func isRole(_ e: ElementInfo, _ role: String) -> Bool {
        let role = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        return [e.role, e.subrole].contains { $0?.compare(role, options: .caseInsensitive) == .orderedSame }
    }

    /// Whether everything but the name is as the target says.
    public func fits(_ e: ElementInfo) -> Bool {
        (role == nil || Self.isRole(e, role!)) && (id == nil || e.identifier == id) && (value == nil || Self.has(Self.text(e.value), value!))
    }

    /// Those that fit. The names decide in steps, and the first step with an answer counts: the whole name, the text that belongs to a control without one, the whole text of a label,
    /// then the same with a part of it.
    /// Of several whole names those spelled exactly like the target win: "Add" is not "add". A part says nothing by its spelling: "all" is in "Install", but may mean "Select All".
    /// With `row` only what is in the rows with that text counts, and the text is chosen first, by the same steps: a row that has it as a whole and not such
    /// an element is not left for one that has a part of it.
    /// `placed`: only those with a place on the screen, as a click needs it. Accessibility also presses the items of a closed menu, which have none.
    public func matches(in tree: ElementTree, parts: Bool = true, placed: Bool = true) -> [Int] {
        let all = tree.elements
        if let ref { return all.indices.filter { all[$0].ref == ref } }
        let places = row.map { tree.rows(with: $0, parts: parts) }.map { isRowAlone ? $0 : tree.all(in: $0) } ?? Array(all.indices)
        let fit = places.filter { fits(all[$0]) && (!placed || (all[$0].frame.map { $0.width > 0 && $0.height > 0 } ?? false)) }
        guard let name else { return fit }
        // Without a role a window or a menu is hardly meant: the button in it with the same name is.
        let named = role == nil ? fit.filter { !all[$0].isWindow && !["Menu", "MenuBar"].contains(all[$0].role) } : fit
        func bare(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        func exact(_ s: String) -> Bool { bare(s) == bare(name) }
        func whole(_ s: String) -> Bool { bare(s).compare(bare(name), options: .caseInsensitive) == .orderedSame }
        func part(_ s: String) -> Bool { Self.has(s, name) && (!Self.saysNo(s) || Self.saysNo(name)) }
        func own(_ e: ElementInfo) -> String? { e.name }
        func beside(_ e: ElementInfo) -> String? { e.label.map { $0.hasSuffix(":") && !name.hasSuffix(":") ? String($0.dropLast()) : $0 } }
        func text(_ e: ElementInfo) -> String? { e.role == "StaticText" ? e.value?.string : nil }
        let steps: [(of: (ElementInfo) -> String?, fits: (String) -> Bool)] = [(own, whole), (beside, whole), (text, whole), (own, part), (beside, part), (text, part)]
        for step in parts ? steps : Array(steps.prefix(3)) {
            let found = named.filter { step.of(all[$0]).map(step.fits) == true }, best = found.filter { step.of(all[$0]).map(exact) == true }
            if !found.isEmpty { return Self.outermost(best.isEmpty ? found : best, tree) }
        }
        return []
    }

    /// For the error when nothing fits: why, and what is there instead. That is the rows when none has the text, what is in the row when that is
    /// there, and else what has the same role or can be pressed.
    public func missing(in tree: ElementTree, placed: Bool = true) -> (why: String, near: [String], hint: String?) {
        let all = tree.elements
        func isMarked(_ i: Int) -> Bool { !all[i].texts.isEmpty || all[i].identifier?.isEmpty == false }
        func told(_ found: some Sequence<Int>) -> [String] { found.prefix(12).map(tree.brief) }
        if let row {
            let rows = tree.rows(with: row)
            guard rows.isEmpty else { return ("the row is there, but there is no such element in it", told(tree.all(in: rows).filter { all[$0].role != "Row" && isMarked($0) }), nil) }
            return ("no row in sight has this text", told(all.indices.filter { all[$0].role == "Row" && tree.text(inRow: $0) != nil }), "Rows that are scrolled out of sight are not known: scroll or filter the table first.")
        }
        if role != nil { return ("there is no such element", told(ElementTarget(role: role).matches(in: tree, placed: placed).filter(isMarked)), nil) }
        // Those without a name only when an identifier was asked for.
        return ("there is no such element", told(all.indices.filter {
            !all[$0].isWindow && all[$0].actions.contains(ElementAction.press.rawValue) && (!placed || (all[$0].frame?.width ?? 0) > 0) && (id == nil ? (all[$0].name ?? all[$0].label)?.isEmpty == false : isMarked($0))
        }), nil)
    }

    /// A button and the label inside it are one thing: the one that can be pressed.
    private static func outermost(_ found: [Int], _ tree: ElementTree) -> [Int] {
        func canPress(_ i: Int) -> Bool { tree.elements[i].actions.contains(ElementAction.press.rawValue) }
        return found.filter { i in
            !found.contains { $0 != i && (tree.inside($0).contains(i) && canPress($0) || tree.inside(i).contains($0) && !canPress(i)) }
        }
    }

    /// "Allow" is a part of "Don’t Allow" and means the opposite. The question about a folder has the buttons "Don’t Allow" and "OK" on macOS 13.
    private static func saysNo(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^(don['’]t|do not)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func has(_ text: String?, _ part: String) -> Bool { text?.range(of: part, options: [.caseInsensitive, .diacriticInsensitive]) != nil }

    /// A value as a target has it.
    public static func text(_ v: JSONValue?) -> String? {
        switch v {
        case .string(let s): s
        case .int(let i): "\(i)"
        case .double(let d): "\(d)"
        case .bool(let b): "\(b)"
        default: nil
        }
    }
}

extension ElementInfo {
    /// What a person reads there.
    fileprivate var texts: [String] { [value?.string, name, label].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
}

extension ElementTree {
    /// The rows of tables and lists with this text in them: those where something has the whole of it, or else, with `parts`, a part. Of rows in rows the inner one.
    public func rows(with text: String, parts: Bool = true) -> [Int] {
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines), rows = elements.indices.filter { elements[$0].role == "Row" }
        func having(_ fits: (String) -> Bool) -> [Int] {
            let found = rows.filter { all(in: [$0]).contains { elements[$0].texts.contains(where: fits) } }
            return found.filter { i in !found.contains { $0 != i && inside(i).contains($0) } }
        }
        for step in [{ $0 == wanted }, { $0.compare(wanted, options: .caseInsensitive) == .orderedSame }] as [(String) -> Bool] {
            let found = having(step)
            if !found.isEmpty { return found }
        }
        return parts ? having { ElementTarget.has($0, wanted) } : []
    }

    /// These rows and what is in them.
    fileprivate func all(in rows: [Int]) -> [Int] { rows.flatMap { [$0] + inside($0) } }
    /// All that is in the rows with this text, or a part of it.
    public func inRows(_ text: String) -> [ElementInfo] { all(in: rows(with: text)).map { elements[$0] } }

    /// The first text in a row, labels before the names of buttons and pictures; not that of `other`.
    fileprivate func text(inRow i: Int, but other: Int? = nil) -> String? {
        let there = all(in: [i]).filter { $0 != other }
        return (there.first { ["StaticText", "TextField"].contains(elements[$0].role) && !elements[$0].texts.isEmpty } ?? there.first { !elements[$0].texts.isEmpty }).map { elements[$0].texts[0] }
    }

    /// ` with "curl"` for a row, ` in the row "curl"` for what is in one: of equal buttons it tells which is which.
    private func row(of i: Int) -> String {
        let own = elements[i].role == "Row"
        guard let row = own ? i : elements[..<i].indices.last(where: { elements[$0].role == "Row" && inside($0).contains(i) }), let text = text(inRow: row, but: i) else { return "" }
        return (own ? " with" : " in the row") + " \"\(text.prefix(60))\""
    }

    /// `Button "Save" #save`, `StaticText = "Ready"`, `Row with "curl"`: short, for a list of what is there.
    public func brief(_ i: Int) -> String {
        let e = elements[i]
        func cut(_ s: String) -> String { "\"\(s.replacing("\n", with: "⏎").prefix(40))\"" }
        var out = e.role
        if let n = [e.name, e.label].compactMap({ $0 }).first(where: { !$0.isEmpty }) { out += " " + cut(n) }
        if let id = e.identifier { out += " #\(id.prefix(40))" }
        if let v = ElementTarget.text(e.value), !v.isEmpty { out += " = " + (e.value?.string == nil ? v : cut(v)) }
        return e.role == "Row" ? out + row(of: i) : out
    }

    /// Several that fit, each on its line with its row and the window it is in.
    public func told(_ found: [Int], _ windows: [WindowInfo]) -> String { found.prefix(12).map { elements[$0].line.told + row(of: $0) + home($0, windows) }.joined(separator: "\n") }

    /// ` in w95 LuLu "LuLu Alert"`: which window it is in. Two alerts of one application have the same title, so the number tells them apart, or else the place.
    public func home(_ i: Int, _ windows: [WindowInfo]) -> String {
        let around = around(i)
        guard let own = around.last(where: { $0.isWindow || $0.role == "Menu" || $0.role == "Popover" }) else { return "" }
        func quoted(_ s: String?) -> String { s.map { $0.isEmpty ? "" : " \"\($0.prefix(60))\"" } ?? "" }
        // A sheet lies in its window and may be no window of its own.
        for e in around.reversed() where e.isWindow {
            guard let f = e.frame else { continue }
            let same = windows.filter { w in abs(w.frame.x - f.x) <= 2 && abs(w.frame.y - f.y) <= 2 && abs(w.frame.width - f.width) <= 2 && abs(w.frame.height - f.height) <= 2 }
            // One right over the other: the one with this title, if that tells.
            let best = same.count > 1 ? same.filter { $0.title == e.name } : same
            if best.count == 1 { return " in " + (e.ref == own.ref ? "" : own.role + quoted(own.name) + " of ") + best[0].id + " " + best[0].app.name + quoted(best[0].title ?? e.name) }
        }
        return " in \(own.role)\(quoted(own.name))" + (own.frame.map { " at \($0.line)" } ?? "")
    }
}

extension WaitCondition {
    /// `window TextEdit "Save"`, `no text "Loading"`
    public var words: String {
        if kind == .command { return "command \(id ?? "?")" + (text.map { " to write \"\($0)\"" } ?? " to end") }
        let quoted = [title, name, text].compactMap { $0.map { "\"\($0)\"" } }
        return ([gone == true ? "no" : nil, active == true ? "active" : nil, kind.rawValue, app, role, event?.rawValue, host] + quoted + [id.map { "#\($0)" }, value.map { "= \"\($0)\"" }, row.map { "in the row \"\($0)\"" }]).compactMap { $0 }.joined(separator: " ")
    }
}
