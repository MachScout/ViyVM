import Foundation
import ViyProtocol

public enum AXFailure: Error, Equatable {
    /// The application did not answer in time.
    case timeout
    /// The element no longer exists.
    case gone
    case unsupported
    case other(Int32)
}

/// What is read of an element at once. The value is not here: it must not even be asked for in password fields.
public struct AXFacts: Equatable, Sendable {
    public var role: String
    public var subrole, title, description, placeholder, help, identifier: String?
    public var enabled = true, focused = false, selected = false
    public var expanded: Bool?
    public var frame: Rect?
    public init(role: String, subrole: String? = nil, title: String? = nil, identifier: String? = nil) {
        self.role = role; self.subrole = subrole; self.title = title; self.identifier = identifier
    }
    public var isSecure: Bool { role == "AXSecureTextField" || subrole == "AXSecureTextField" }
    /// A field for text.
    public var isText: Bool { isSecure || ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) }
    /// The identifier, if somebody gave it. Those that macOS makes up differ from version to version.
    public var given: String? { identifier.flatMap { $0.isEmpty || $0.hasPrefix("_NS:") ? nil : $0 } }
    public var name: String? { [title, description, placeholder, help].lazy.compactMap { $0 }.first { !$0.isEmpty } }
}

extension AXFacts {
    /// Safari 17 of macOS 14 puts into the title of a control in its label also what stands in it, and dots for a password: "Mail" becomes "Mail anna".
    /// Then it has another name with every letter and every choice, and a password tells its length.
    /// `both` reads title and value of one moment, for somebody may be typing; it is not called for a password.
    public mutating func takeContentOutOfTitle(_ both: () -> (title: String, value: JSONValue)?) {
        func words(_ s: String) -> [Substring] { s.split(whereSeparator: \.isWhitespace) }
        guard isText || ["AXPopUpButton", "AXSlider"].contains(role), let title, !title.isEmpty else { return }
        if isSecure { self.title = words(title).filter { $0.contains { $0 != "•" } }.joined(separator: " "); return }
        guard let now = both() else { return }
        let all = words(now.title)
        // A number may be written in more than one way.
        let content = now.value.string.map(words) ?? all.last { Double($0) != nil && Double($0) == now.value.number }.map { [$0] } ?? []
        // The last place: words of the label may be the same, and mostly the control comes after them. When there is nothing else, it is the name.
        guard !content.isEmpty, content.count < all.count, let i = (0...(all.count - content.count)).last(where: { all[$0..<($0 + content.count)].elementsEqual(content) }) else { return }
        self.title = (all[..<i] + all[(i + content.count)...]).joined(separator: " ")
    }
}

/// An element of some application. Equal nodes are the same element.
public protocol AXNode: Hashable, Sendable {
    func facts() throws -> AXFacts
    func value() throws -> JSONValue?
    func canSetValue() throws -> Bool
    func actionNames() throws -> [String]
    /// Only the visible rows of tables.
    func children(_ facts: AXFacts) throws -> [Self]
    /// Text of the label that belongs to the element.
    func label() throws -> String?
    func perform(_ action: String) throws
    func set(value: JSONValue) throws
    func focus() throws
    /// Another element that an attribute of this one names.
    func related(_ attribute: String) throws -> Self?
    /// The address when this is a web page or a frame in one, empty when it does not tell it, and nil when it is something else.
    func pageAddress() throws -> String?
    /// Turns the mouse wheel over a point of it, by so many points. False when something else would get it.
    func wheel(at p: (x: Double, y: Double), by d: (x: Double, y: Double)) throws -> Bool
}

extension AXNode {
    public func related(_ attribute: String) throws -> Self? { nil }
    public func pageAddress() throws -> String? { nil }
    /// An element that does not say what it is may be a frame of another site, so it counts as a page without an address.
    public static func pageAddress(role: String?, _ address: () throws -> String?) rethrows -> String? {
        guard let role else { return "" }
        return role == "AXWebArea" ? try address() ?? "" : nil
    }
    public func wheel(at p: (x: Double, y: Double), by d: (x: Double, y: Double)) throws -> Bool { false }

    static var editableRoles: Set<String> { ["AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXSlider", "AXIncrementor", "AXDateTimeArea", "AXScrollBar"] }
    /// These have their name as their own title, or somebody has to say where it is.
    static var labelledRoles: Set<String> { ["AXCheckBox", "AXRadioButton", "AXPopUpButton"] }
    static var expandableRoles: Set<String> { ["AXDisclosureTriangle", "AXComboBox", "AXPopUpButton", "AXMenuButton", "AXRow"] }
    static var focusableRoles: Set<String> { ["AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXTable", "AXOutline", "AXList", "AXWebArea"] }

    /// The element as clients see it; `ref` and `depth` are for the caller to fill in.
    public func describe(valueLength: Int = 2000) throws -> (facts: AXFacts, info: ElementInfo) {
        let f = try facts()
        func short(_ s: String) -> String { s.count > valueLength ? s.prefix(valueLength) + "…" : s }
        var info = ElementInfo(ref: "", depth: 0, role: Self.plain(f.role), subrole: f.subrole.map(Self.plain), name: f.name.map(short), identifier: f.given, frame: f.frame)
        // The application may lack any of the rest; only its silence or the end of the element matters.
        func optional<T>(_ read: () throws -> T?) throws -> T? {
            do { return try read() } catch let e as AXFailure where e != .timeout && e != .gone { return nil }
        }
        let editable = Self.editableRoles.contains(f.role) || f.isSecure
        if info.name == nil, editable { info.name = try optional(label).flatMap { $0.isEmpty ? nil : short($0) } }
        if !f.isSecure, let v = try optional(value) {
            if case .string(let s) = v { if !s.isEmpty { info.value = .string(short(s)) } } else { info.value = v }
        }
        if info.name == nil, Self.labelledRoles.contains(f.role) || info.isSwitch { info.label = try optional(label).flatMap { $0.isEmpty ? nil : short($0) } }
        if !f.enabled { info.states.append("disabled") }
        if f.focused { info.states.append("focused") }
        if f.selected { info.states.append("selected") }
        // Web pages call everything collapsed.
        if f.expanded == true { info.states.append("expanded") } else if f.expanded == false, Self.expandableRoles.contains(f.role) { info.states.append("collapsed") }
        if f.isSecure { info.states.append("secure") }

        let names = Set(try optional(actionNames) ?? [])
        for a in [ElementAction.press, .showMenu, .scrollToVisible] where a.names.contains(where: names.contains) { info.actions.append(a.rawValue) }
        if editable, try optional(canSetValue) == true { info.actions.append(ElementAction.setValue.rawValue) }
        if Self.focusableRoles.contains(f.role) || f.isSecure { info.actions.append(ElementAction.focus.rawValue) }
        return (f, info)
    }

    static func plain(_ role: String) -> String { role.hasPrefix("AX") ? String(role.dropFirst(2)) : role }
}

extension ElementAction {
    /// The Accessibility actions that do it, best first.
    var names: [String] {
        switch self {
        case .press: ["AXPress", "AXPick", "AXConfirm"]
        case .showMenu: ["AXShowMenu"]
        case .scrollToVisible: ["AXScrollToVisible"]
        case .setValue, .focus: []
        }
    }
}
