import Foundation
import ViyCore
import ViyProtocol

enum TextMatch: Sendable, Equatable {
    case whole(String), part(String)
    func fits(_ s: String?) -> Bool {
        guard let s else { return false }
        return switch self {
        case .whole(let t): s == t
        case .part(let t): s.range(of: t, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

/// What an element has to be like. What is nil does not matter.
struct Criteria: Sendable {
    var role: Role?
    var subrole, id: String?
    var name: TextMatch?
    var value: ElementValue?
    /// A text in it or in something inside it.
    var holds: TextMatch?
    var condition: (@Sendable (ElementInfo) -> Bool)?
    /// Which of several, counted from 0.
    var index: Int?

    func hasRole(_ e: ElementInfo) -> Bool {
        guard let role else { return true }
        // Save panels and dialogs come as sheets or as windows, whatever the application and the version of macOS like.
        if role == .window { return e.isWindow }
        // A password field is a text field with a subrole.
        return e.role == role.rawValue || e.subrole == role.rawValue
    }

    /// `byLabel`: the text that belongs to a control without a name takes the place of the name.
    func fits(_ e: ElementInfo, byLabel: Bool = false) -> Bool {
        guard hasRole(e), subrole == nil || e.subrole == subrole, id == nil || e.identifier == id, value?.fits(e.value) ?? true else { return false }
        // The text of a label is its value.
        if let name, byLabel ? !name.fits(e.label) : !name.fits(e.name) && !(e.role == Role.text.rawValue && name.fits(e.value?.string)) { return false }
        return condition?(e) ?? true
    }

    /// `with id "x"`, `"Save"` and so on.
    var words: String {
        var out: [String] = []
        if let id { out.append("with id \"\(id)\"") }
        switch name {
        case .whole(let t): out.append("\"\(t)\"")
        case .part(let t): out.append("with \"\(t)\" in its name")
        case nil: break
        }
        switch holds {
        case .whole(let t): out.append("with the text \"\(t)\"")
        case .part(let t): out.append("with \"\(t)\" in its text")
        case nil: break
        }
        if let subrole { out.append("of the subrole \(subrole)") }
        if let value { out.append("with the value \(value)") }
        if condition != nil { out.append("that meets the condition of the test") }
        if let index { out.append("[\(index)]") }
        return out.joined(separator: " ")
    }
    var noun: Noun { Noun(role) }
    /// The thing with all that is known of it: `Button "Save"`, or `button "Save"` with `inside` a sentence.
    func told(inside: Bool = false) -> String { [inside ? noun.one : noun.one.capitalizedFirst, words].filter { !$0.isEmpty }.joined(separator: " ") }
}

struct Noun {
    var one, many: String
    init(_ role: Role?) {
        (one, many) = switch role {
        case nil: ("element", "elements")
        case .button: ("button", "buttons")
        case .window, .sheet: ("window", "windows")
        case .textField, .secureTextField: ("field", "fields")
        case .textArea: ("text area", "text areas")
        case .checkBox: ("check box", "check boxes")
        case .radioButton: ("radio button", "radio buttons")
        case .popUpButton: ("pop-up button", "pop-up buttons")
        case .menuItem: ("menu item", "menu items")
        case .text: ("text", "texts")
        case .row: ("row", "rows")
        case .group: ("group", "groups")
        case .link: ("link", "links")
        case let r?: ("element \(r.rawValue)", "elements \(r.rawValue)")
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

typealias Tree = ElementTree

extension ElementTree {
    enum Outcome: Sendable, Equatable { case one(Int), none(step: Int, inside: Int?), many(step: Int, [Int]) }

    func find(_ steps: [Criteria], from start: Int? = nil) -> Outcome {
        var place = start
        for (n, c) in steps.enumerated() {
            var found = inside(place).filter { c.fits(elements[$0]) }
            if found.isEmpty, c.name != nil { found = inside(place).filter { c.fits(elements[$0], byLabel: true) } }
            if let t = c.holds {
                found = found.filter { i in ([i] + inside(i)).contains { t.fits(elements[$0].name) || t.fits(elements[$0].value?.string) } }
                // A window holds what its sheet holds; the sheet is the one that is meant, and so with a row in a row.
                found = found.filter { i in !found.contains { $0 != i && inside(i).contains($0) } }
            }
            if let index = c.index { found = found.indices.contains(index) ? [found[index]] : [] }
            switch found.count {
            case 0: return .none(step: n, inside: place)
            case 1: place = found[0]
            default: return .many(step: n, found)
            }
        }
        return place.map { .one($0) } ?? .none(step: 0, inside: nil)
    }
}
