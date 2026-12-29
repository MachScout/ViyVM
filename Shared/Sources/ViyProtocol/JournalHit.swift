import Foundation

/// The element that an action went to, as the runner saw it right before. Only journals have it; no answer to a client does.
public struct JournalHit: Codable, Equatable, Sendable {
    /// What tells the element from all others in its window, the most stable of what does. Counted the way `ViyTest` searches.
    public enum Way: String, Codable, Sendable {
        case id, name, row
        /// It is the only one of its role.
        case role
        /// Nothing but its place among others that are the same.
        case place
    }

    public struct Window: Codable, Equatable, Sendable {
        public var id, title: String?
        /// The application has more windows with this title.
        public var several: Bool?
        /// For a window without an identifier and a title: a text in it.
        public var text: String?
        /// The open or save panel of macOS.
        public var panel: Bool?
        public init(id: String? = nil, title: String? = nil, several: Bool? = nil, text: String? = nil, panel: Bool? = nil) {
            self.id = id; self.title = title; self.several = several; self.text = text; self.panel = panel
        }
    }

    /// Which action of the request, counted from 1.
    public var action: Int
    /// It is where a drag ended.
    public var to: Bool?
    public var role: String
    /// The name, or the text that belongs to a control without one.
    public var id, name: String?
    public var way: Way
    /// A text that only the row of the element has.
    public var row: String?
    /// Which one, counted from 0: of those with the same role and name, in the row if that is known.
    public var index: Int?
    /// Of the application: the bundle identifier and the name.
    public var app, appName: String?
    public var window: Window?
    /// A field that had a text in it already.
    public var filled: Bool?
    /// Not all elements could be read, so others may fit too.
    public var partly: Bool?

    public init(action: Int, to: Bool? = nil, role: String, id: String? = nil, name: String? = nil, way: Way, row: String? = nil, index: Int? = nil, app: String? = nil, appName: String? = nil,
                window: Window? = nil, filled: Bool? = nil, partly: Bool? = nil) {
        self.action = action; self.to = to; self.role = role; self.id = id; self.name = name; self.way = way; self.row = row; self.index = index; self.app = app; self.appName = appName
        self.window = window; self.filled = filled; self.partly = partly
    }
}

/// Answer of `vm.journal`: what has been done in a VM since it started.
public struct JournalPage: Codable, Sendable {
    public var head: JournalHead
    public var entries: [JournalEntry]
    /// Who asks, as the journal calls them.
    public var you: String
    /// How often the VM had been started before, since it was made: those runs have journals of their own.
    public var earlier: Int?
    public init(head: JournalHead, entries: [JournalEntry], you: String, earlier: Int? = nil) { self.head = head; self.entries = entries; self.you = you; self.earlier = earlier }
}
