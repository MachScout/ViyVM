import Foundation

/// A part of the interface, read through Accessibility.
public struct ElementInfo: Codable, Equatable, Sendable {
    /// Names the element in later calls, until it goes away or turns into another one.
    public var ref: String
    public var depth: Int
    /// Role and subrole as Accessibility gives them, without "AX".
    public var role: String
    public var subrole: String?
    public var name: String?
    /// What the developer calls it (`accessibilityIdentifier`); without those macOS makes up itself, such as `_NS:34`.
    public var identifier: String?
    /// For a control without a name: the text that belongs to it, as Accessibility says or because it stands beside it.
    public var label: String?
    /// Text, number or true/false. Never there for password fields.
    public var value: JSONValue?
    public var states: [String]
    public var actions: [String]
    public var frame: Rect?
    public init(ref: String, depth: Int, role: String, subrole: String? = nil, name: String? = nil, identifier: String? = nil, value: JSONValue? = nil, states: [String] = [], actions: [String] = [], frame: Rect? = nil) {
        self.ref = ref; self.depth = depth; self.role = role; self.subrole = subrole; self.name = name; self.identifier = identifier; self.value = value
        self.states = states; self.actions = actions; self.frame = frame
    }
}

extension ElementInfo {
    /// A switch of AppKit is a `Button` in macOS 13, and only its value tells it from others.
    public var isSwitch: Bool { role == "Button" && value != nil && value?.string == nil }
}

extension [ElementInfo] {
    private static var labelled: Set<String> { ["CheckBox", "RadioButton", "PopUpButton", "TextField", "SecureTextField", "ComboBox"] }
    /// What holds things together that belong together: a text outside of it says nothing about a control in it.
    private static var holders: Set<String> { ["Window", "Sheet", "Drawer", "Popover", "ScrollArea", "Row", "Menu", "TabGroup", "WebArea"] }
    /// Lies between a control and a text without coming between them.
    private static var background: Set<String> { ["Image", "Cell", "Column", "Group", "Splitter", "ScrollBar", "Table", "Outline", "List"] }
    /// A button of this kind has its text right after it.
    private static var beside: Double { 14 }

    /// Fills in `label` for controls without a name from the text on the same line, and leaves it out where that is not clear.
    /// Elements are given parents before children.
    public func labelled() -> [ElementInfo] {
        func isText(_ e: ElementInfo) -> Bool { e.role == "StaticText" || e.role == "TextField" && !e.actions.contains(ElementAction.setValue.rawValue) && !e.states.contains("secure") }
        func text(_ e: ElementInfo) -> String? {
            let s = (e.value?.string ?? e.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? nil : s
        }
        func needs(_ e: ElementInfo) -> Bool { (Self.labelled.contains(e.role) || e.isSwitch) && (e.name ?? "").isEmpty && e.label == nil && !isText(e) && e.frame.map { $0.area > 0 } == true }
        guard contains(where: needs) else { return self }

        var open: [(depth: Int, index: Int, holds: Bool)] = [], home: [Int] = []
        for (i, e) in enumerated() {
            while let last = open.last, last.depth >= e.depth { open.removeLast() }
            home.append(open.last { $0.holds }?.index ?? -1)
            open.append((e.depth, i, Self.holders.contains(e.role)))
        }
        // Only what can come beside a control: its own parts, such as the text in a pop-up button, are inside of it.
        let rows = Dictionary(grouping: indices.filter { i in self[i].frame.map { $0.area > 0 } == true && !Self.holders.contains(self[i].role) && !Self.background.contains(self[i].role) && (!isText(self[i]) || text(self[i]) != nil) }, by: { home[$0] })

        /// The nearest on one side, and the space between. Of a title with a smaller text under it the title.
        func neighbour(_ i: Int, right: Bool) -> (index: Int, gap: Double)? {
            guard let f = self[i].frame else { return nil }
            let there = (rows[home[i]] ?? []).compactMap { j -> (index: Int, gap: Double, frame: Rect)? in
                guard j != i, let o = self[j].frame, Swift.min(f.maxY, o.maxY) - Swift.max(f.y, o.y) >= Swift.min(f.height, o.height) / 4 else { return nil }
                let gap = right ? o.x - f.maxX : f.x - o.maxX
                return gap >= -2 ? (j, gap, o) : nil
            }
            guard let nearest = there.min(by: { $0.gap < $1.gap }) else { return nil }
            guard isText(self[nearest.index]) else { return (nearest.index, nearest.gap) }
            let stack = there.filter { isText(self[$0.index]) && abs($0.frame.x - nearest.frame.x) <= 4 }
            let top = stack.min { $0.frame.y < $1.frame.y } ?? nearest
            return (top.index, nearest.gap)
        }
        func isButton(_ e: ElementInfo) -> Bool { e.role == "CheckBox" || e.role == "RadioButton" || e.isSwitch }
        func near(_ i: Int, right: Bool) -> (index: Int, gap: Double)? { neighbour(i, right: right).flatMap { isText(self[$0.index]) ? $0 : nil } }
        /// The text on the left, unless it belongs to a button before it.
        func before(_ i: Int) -> Int? {
            guard let l = near(i, right: false) else { return nil }
            if let b = neighbour(l.index, right: false), isButton(self[b.index]), (self[b.index].name ?? "").isEmpty, b.gap <= Self.beside { return nil }
            return l.index
        }

        var out = self
        for i in indices where needs(self[i]) {
            var found: Int?
            if isButton(self[i]) {
                let after = near(i, right: true), left = near(i, right: false)
                if let after, after.gap <= Self.beside {
                    // Right between two texts nobody can tell.
                    if left.map({ $0.gap > Self.beside }) ?? true || before(i) == nil { found = after.index }
                } else if after == nil { found = before(i) }
            } else { found = before(i) }
            out[i].label = found.flatMap { text(self[$0]) }
        }
        return out
    }
}

extension ElementList {
    /// With the texts that belong to controls without a name.
    public func labelled() -> ElementList {
        var out = self
        out.elements = elements.labelled(); out.floating = floating?.map { $0.labelled() }
        return out
    }
}

public struct ElementsRequest: Codable, Sendable {
    public enum Scope: String, Codable, Sendable, CaseIterable {
        /// What the person at the screen deals with: the focused window and the windows that lie above the ordinary ones.
        case front
        /// The focused window of the active application.
        case focused
        /// The menu bar of the active application, with the items of closed menus too. Items with the state `submenu`
        /// have more inside; read it by their ref. The application may hang for some seconds while it fills a submenu.
        case menuBar = "menu_bar"
        /// Every application with a window on the screen.
        case screen
    }
    public var scope: Scope?
    /// A window of `windows.list` instead of a scope.
    public var window: String?
    /// The element and what is inside it, instead of a scope.
    public var ref: String?
    /// Name or bundle identifier of an application, for all of its windows and its icons in the menu bar, instead of a scope.
    public var app: String?
    /// Also groups that have nothing but an identifier; web pages are full of them.
    public var identified: Bool?
    public var depth: Int?
    public var limit: Int?
    public var seconds: Double?
    public init(scope: Scope? = nil, window: String? = nil, ref: String? = nil, app: String? = nil, identified: Bool? = nil, depth: Int? = nil, limit: Int? = nil, seconds: Double? = nil) {
        self.scope = scope; self.window = window; self.ref = ref; self.app = app; self.identified = identified; self.depth = depth; self.limit = limit; self.seconds = seconds
    }
}

public struct ElementList: Codable, Sendable {
    /// Parents before children, `depth` says how deep.
    public var elements: [ElementInfo]
    public var app: AppInfo?
    public var window: WindowInfo?
    /// Why something is missing: `depth`, `limit`, `time`, `size`, or `no_answer` for a part the application
    /// kept silent about. Empty when the list is complete.
    public var truncated: [String]
    /// Applications that did not answer; what they gave before is in the list.
    public var unresponsive: [AppInfo]
    /// Menus, panels and dialogs of the system above the ordinary windows, front to back, each with its window.
    public var floating: [ElementList]?
    /// The elements of the window and of everything above it.
    public var all: [ElementInfo] { elements + (floating ?? []).flatMap(\.all) }
    public init(elements: [ElementInfo], app: AppInfo? = nil, window: WindowInfo? = nil, truncated: [String] = [], unresponsive: [AppInfo] = []) {
        self.elements = elements; self.app = app; self.window = window; self.truncated = truncated; self.unresponsive = unresponsive
    }
}

public enum ElementAction: String, Codable, Sendable, CaseIterable {
    case press, setValue = "set_value", focus, scrollToVisible = "scroll_to_visible", showMenu = "show_menu"
}

public struct ElementActionRequest: Codable, Sendable {
    public var ref: String
    public var action: ElementAction
    /// For `set_value`.
    public var value: JSONValue?
    public init(ref: String, action: ElementAction, value: JSONValue? = nil) { self.ref = ref; self.action = action; self.value = value }
}

public struct ElementActionResult: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case changed
        /// The element itself looks as before; something else may have changed.
        case unchanged
        case gone
        /// The action was sent, but the application did not say what came of it.
        case unknown
    }
    public var outcome: Outcome
    /// The element after the action.
    public var element: ElementInfo?
    public init(outcome: Outcome, element: ElementInfo? = nil) { self.outcome = outcome; self.element = element }
}
