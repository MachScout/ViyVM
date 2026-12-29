import Foundation

/// Something to wait for. Which fields count depends on the kind; texts match when they contain the given one, whatever the case.
public struct WaitCondition: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case window, element, event, text, app, connection, lookup
        /// The screen has stopped changing.
        case still
        /// A command in the background has ended, or its output has had the text.
        case command
    }
    public var kind: Kind
    /// The opposite: the window, element or text is not there, the application does not run.
    public var gone: Bool?
    /// For `app`: it is also in front, so that it gets the keyboard.
    public var active: Bool?
    /// Name or bundle identifier of an application. For `window`, `event` and `app`.
    public var app: String?
    /// Title of a window; needs Accessibility. For `window` and `event`.
    public var title: String?
    /// Role without "AX", such as Button. For `element`.
    public var role: String?
    public var name: String?
    public var value: String?
    /// Identifier, all of it. For `element` and `window`; for `command` what `vm.exec` told.
    public var id: String?
    /// A text in the row of the table or list that the element is in, as for a click.
    public var row: String?
    /// Where to look for the element; the focused window without it.
    public var scope: ElementsRequest.Scope?
    /// For `event`.
    public var event: EventType?
    /// Text on the screen, or for `command` in what it writes.
    public var text: String?
    /// Part of the screen to read. For `text`.
    public var region: Rect?
    /// Server: a name, `*.name` or an address. For `connection`, which counts when it begins or sends something, and for `lookup`, a question to DNS. Needs network control.
    public var host: String?

    public init(_ kind: Kind, gone: Bool? = nil, active: Bool? = nil, app: String? = nil, title: String? = nil, role: String? = nil, name: String? = nil, value: String? = nil, id: String? = nil,
                row: String? = nil, scope: ElementsRequest.Scope? = nil, event: EventType? = nil, text: String? = nil, region: Rect? = nil, host: String? = nil) {
        self.id = id; self.host = host; self.kind = kind; self.gone = gone; self.active = active; self.app = app; self.title = title; self.role = role; self.name = name; self.value = value
        self.row = row; self.scope = scope; self.event = event; self.text = text; self.region = region
    }
}

public struct WaitRequest: Codable, Sendable {
    public enum Mode: String, Codable, Sendable { case any, all }
    public var conditions: [WaitCondition]
    /// `all` without it.
    public var mode: Mode?
    /// Seconds; 10 without it, at most 60, with a command 600.
    public var timeout: Double?
    /// Events after this cursor count too. Without it only those after the call.
    public var since: String?
    /// The same for the network, with a cursor of its log.
    public var networkSince: String?
    public init(conditions: [WaitCondition], mode: Mode? = nil, timeout: Double? = nil, since: String? = nil, networkSince: String? = nil) { self.networkSince = networkSince; self.conditions = conditions; self.mode = mode; self.timeout = timeout; self.since = since }
}

public struct WaitFound: Codable, Equatable, Sendable {
    /// Which condition, counted from 0.
    public var condition: Int
    public var window: WindowInfo?
    public var element: ElementInfo?
    public var event: VMEvent?
    public var app: AppInfo?
    public var text: String?
    /// Of the text.
    public var frame: Rect?
    public var connection: NetworkConnection?
    public var lookup: NetworkLookup?
    /// With the end of its output.
    public var command: CommandState?
    public init(condition: Int, window: WindowInfo? = nil, element: ElementInfo? = nil, event: VMEvent? = nil, app: AppInfo? = nil, text: String? = nil, frame: Rect? = nil, connection: NetworkConnection? = nil, lookup: NetworkLookup? = nil, command: CommandState? = nil) {
        self.connection = connection; self.lookup = lookup; self.command = command
        self.condition = condition; self.window = window; self.element = element; self.event = event; self.app = app; self.text = text; self.frame = frame
    }
}

public struct WaitResult: Codable, Sendable {
    public var satisfied: Bool
    public var seconds: Double
    /// Conditions that hold, with what was found.
    public var found: [WaitFound]
    /// How things are, when the time ran out.
    public var state: VMStatus?
    public init(satisfied: Bool, seconds: Double, found: [WaitFound], state: VMStatus? = nil) { self.satisfied = satisfied; self.seconds = seconds; self.found = found; self.state = state }
}
