import Foundation

public struct Rect: Codable, Hashable, Sendable {
    public var x, y, width, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    /// Most of them come from the VM, and `Int` ends the process at a number that does not fit. No screen or page is this large.
    public static let most = 1e9
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d(_ k: CodingKeys) throws -> Double { min(Self.most, max(-Self.most, try c.decode(Double.self, forKey: k))) }
        self.init(x: try d(.x), y: try d(.y), width: try d(.width), height: try d(.height))
    }
}

public enum VMState: String, Codable, Sendable {
    case stopped, starting, running, guestReady = "guest_ready", stopping, failed
    /// Off, with its memory in a file: the next start goes on from there.
    case saved
    case saving
    /// It stands still in the memory of this Mac, and goes on when asked.
    case paused

    /// No process has the VM.
    public var isOff: Bool { [.stopped, .saved, .failed].contains(self) }
}

/// One step of `vm.input`. Coordinates are pixels of the full screenshot, from the top left.
public enum InputAction: Equatable, Sendable {
    public enum Button: String, Codable, Sendable { case left, right }
    public enum Direction: String, Codable, Sendable { case up, down, left, right }

    case click(x: Double, y: Double, button: Button = .left, count: Int = 1, modifiers: [String] = [])
    case move(x: Double, y: Double)
    case drag(x: Double, y: Double, toX: Double, toY: Double)
    /// Direction names what comes into view: `down` shows what is below.
    case scroll(x: Double, y: Double, direction: Direction, amount: Int)
    case key(String)
    case type(String)
    /// The same with a value of an account, `field` of it: nobody gets to read what was typed, neither in the journal nor in an error.
    case secret(String, field: String)
    /// Through the guest's pasteboard, so any language and any length; what was on it comes back.
    case paste(String)
    /// Gives a path in the VM to the open or save panel on the screen, and confirms it. Waits up to `ms` for the panel.
    case chooseFile(path: String, ms: Int? = nil)
    case wait(ms: Int)
    /// Until it is so, for at most `ms`. When the time runs out, what comes after it is not done.
    case waitFor(WaitCondition, ms: Int? = nil)
    /// Clicks the middle of an element as soon as a person could.
    case clickElement(ElementTarget, button: Button = .left, count: Int = 1, modifiers: [String] = [], ms: Int? = nil)
    case moveTo(ElementTarget, ms: Int? = nil)
}

/// The element that an action is for: everything that is given has to fit, and only one may.
public struct ElementTarget: Codable, Equatable, Sendable {
    /// From an earlier list; then nothing else is needed.
    public var ref: String?
    /// Role without "AX", such as Button.
    public var role: String?
    /// The whole name, or a part of it when nothing has it as a whole. The text of a label counts when no name fits.
    public var name: String?
    /// Part of the value.
    public var value: String?
    /// Identifier, all of it.
    public var id: String?
    /// A text in the row of the table or list that it is in: the whole of it, or a part when no row has it as a whole. Alone it means the row itself.
    public var row: String?
    /// Where to look; the focused window and what lies above it without it.
    public var scope: ElementsRequest.Scope?
    public init(ref: String? = nil, role: String? = nil, name: String? = nil, value: String? = nil, id: String? = nil, row: String? = nil, scope: ElementsRequest.Scope? = nil) {
        self.ref = ref; self.role = role; self.name = name; self.value = value; self.id = id; self.row = row; self.scope = scope
    }
}

/// Answer of `vm.input`: what came of the actions that had to look or to wait.
public struct InputResult: Codable, Equatable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        /// Which action, counted from 1.
        public var action: Int
        /// Seconds until it could go on.
        public var seconds: Double
        /// What was clicked.
        public var element: ElementInfo?
        /// What a condition found.
        public var found: WaitFound?
        /// For `still`: false when the screen went on moving until the time was out.
        public var still: Bool?
        /// Something else that is worth knowing.
        public var note: String?
        public init(action: Int, seconds: Double, element: ElementInfo? = nil, found: WaitFound? = nil, still: Bool? = nil, note: String? = nil) {
            self.note = note; self.action = action; self.seconds = seconds; self.element = element; self.found = found; self.still = still
        }
    }
    public var steps: [Step]?
    public init(steps: [Step]? = nil) { self.steps = steps }
}

extension InputAction: Codable {
    private enum Keys: String, CodingKey { case action, x, y, toX, toY, button, count, modifiers, direction, amount, keys, text, secret, path, ms, element, condition = "for" }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func d(_ k: Keys) throws -> Double {
            let n = try c.decode(Double.self, forKey: k)
            guard abs(n) <= Rect.most else { throw DecodingError.dataCorruptedError(forKey: k, in: c, debugDescription: "\(n) is on no screen") }
            return n
        }
        let name = try c.decode(String.self, forKey: .action), ms = try c.decodeIfPresent(Int.self, forKey: .ms)
        if let element = try c.decodeIfPresent(ElementTarget.self, forKey: .element) {
            guard !c.contains(.x), !c.contains(.y) else { throw DecodingError.dataCorruptedError(forKey: .element, in: c, debugDescription: "give either element or x and y") }
            switch name {
            case "click": self = .clickElement(element, button: try c.decodeIfPresent(Button.self, forKey: .button) ?? .left, count: try c.decodeIfPresent(Int.self, forKey: .count) ?? 1,
                                               modifiers: try c.decodeIfPresent([String].self, forKey: .modifiers) ?? [], ms: ms)
            case "move": self = .moveTo(element, ms: ms)
            default: throw DecodingError.dataCorruptedError(forKey: .element, in: c, debugDescription: "only click and move take an element; to type into one, click it first")
            }
            return
        }
        if ["click", "move"].contains(name), !c.contains(.x), !c.contains(.y) { throw DecodingError.dataCorruptedError(forKey: .action, in: c, debugDescription: "\(name) needs x and y, or an element") }
        switch name {
        case "click":
            self = .click(x: try d(.x), y: try d(.y), button: try c.decodeIfPresent(Button.self, forKey: .button) ?? .left,
                          count: try c.decodeIfPresent(Int.self, forKey: .count) ?? 1,
                          modifiers: try c.decodeIfPresent([String].self, forKey: .modifiers) ?? [])
        case "move": self = .move(x: try d(.x), y: try d(.y))
        case "drag": self = .drag(x: try d(.x), y: try d(.y), toX: try d(.toX), toY: try d(.toY))
        case "scroll":
            self = .scroll(x: try d(.x), y: try d(.y), direction: try c.decode(Direction.self, forKey: .direction),
                           amount: try c.decodeIfPresent(Int.self, forKey: .amount) ?? 5)
        case "key": self = .key(try c.decode(String.self, forKey: .keys))
        case "type":
            let text = try c.decode(String.self, forKey: .text)
            self = try c.decodeIfPresent(String.self, forKey: .secret).map { .secret(text, field: $0) } ?? .type(text)
        case "paste": self = .paste(try c.decode(String.self, forKey: .text))
        case "choose_file": self = .chooseFile(path: try c.decode(String.self, forKey: .path), ms: ms)
        case "wait": self = try c.decodeIfPresent(WaitCondition.self, forKey: .condition).map { .waitFor($0, ms: ms) } ?? .wait(ms: c.decode(Int.self, forKey: .ms))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .action, in: c, debugDescription: "unknown action \"\(other)\"")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .click(let x, let y, let button, let count, let modifiers):
            try c.encode("click", forKey: .action); try c.encode(x, forKey: .x); try c.encode(y, forKey: .y)
            try c.encode(button, forKey: .button); try c.encode(count, forKey: .count)
            if !modifiers.isEmpty { try c.encode(modifiers, forKey: .modifiers) }
        case .move(let x, let y): try c.encode("move", forKey: .action); try c.encode(x, forKey: .x); try c.encode(y, forKey: .y)
        case .drag(let x, let y, let toX, let toY):
            try c.encode("drag", forKey: .action); try c.encode(x, forKey: .x); try c.encode(y, forKey: .y)
            try c.encode(toX, forKey: .toX); try c.encode(toY, forKey: .toY)
        case .scroll(let x, let y, let direction, let amount):
            try c.encode("scroll", forKey: .action); try c.encode(x, forKey: .x); try c.encode(y, forKey: .y)
            try c.encode(direction, forKey: .direction); try c.encode(amount, forKey: .amount)
        case .key(let k): try c.encode("key", forKey: .action); try c.encode(k, forKey: .keys)
        case .type(let t): try c.encode("type", forKey: .action); try c.encode(t, forKey: .text)
        case .secret(let t, let field): try c.encode("type", forKey: .action); try c.encode(t, forKey: .text); try c.encode(field, forKey: .secret)
        case .paste(let t): try c.encode("paste", forKey: .action); try c.encode(t, forKey: .text)
        case .chooseFile(let path, let ms): try c.encode("choose_file", forKey: .action); try c.encode(path, forKey: .path); try c.encodeIfPresent(ms, forKey: .ms)
        case .wait(let ms): try c.encode("wait", forKey: .action); try c.encode(ms, forKey: .ms)
        case .waitFor(let condition, let ms): try c.encode("wait", forKey: .action); try c.encode(condition, forKey: .condition); try c.encodeIfPresent(ms, forKey: .ms)
        case .clickElement(let e, let button, let count, let modifiers, let ms):
            try c.encode("click", forKey: .action); try c.encode(e, forKey: .element); try c.encodeIfPresent(ms, forKey: .ms)
            try c.encode(button, forKey: .button); try c.encode(count, forKey: .count)
            if !modifiers.isEmpty { try c.encode(modifiers, forKey: .modifiers) }
        case .moveTo(let e, let ms): try c.encode("move", forKey: .action); try c.encode(e, forKey: .element); try c.encodeIfPresent(ms, forKey: .ms)
        }
    }
}

extension InputAction {
    /// The parameters of `vm.input` as they may be told and written down: without what is typed as a secret, however short that is.
    /// It looks at the JSON, so it also holds for actions that can't be read as such.
    public static func told(_ params: JSONValue) -> JSONValue {
        guard case .object(var o) = params, case .array(let actions)? = o["actions"] else { return params }
        o["actions"] = .array(actions.map { a in
            guard case .object(var fields) = a, let secret = fields["secret"] else { return a }
            fields["text"] = .string("‹macos.\(secret.string ?? "secret")›")
            return .object(fields)
        })
        return .object(o)
    }
}

public struct ScreenshotRequest: Codable, Sendable {
    public var region: Rect?
    public var maxWidth: Int?
    /// Every pixel of a Retina screen, so two for a point. Otherwise a pixel of the picture is a point.
    public var full: Bool?
    public init(region: Rect? = nil, maxWidth: Int? = nil, full: Bool? = nil) { self.region = region; self.maxWidth = maxWidth; self.full = full }
}

/// The PNG follows as stream `stream`. A point of the picture is `region.x + px / scale` on the screen.
public struct ScreenshotInfo: Codable, Sendable {
    public var stream: UInt32
    public var width, height: Int
    public var region: Rect
    public var scale: Double
    public var source: String
    /// As in `VMStatus`.
    public var frozen: Double?
    public init(stream: UInt32, width: Int, height: Int, region: Rect, scale: Double, source: String, frozen: Double? = nil) {
        self.stream = stream; self.width = width; self.height = height; self.region = region; self.scale = scale; self.source = source; self.frozen = frozen
    }
}

public struct AppInfo: Codable, Hashable, Sendable {
    public var pid: Int32
    public var name: String
    public var bundleID: String?
    public init(pid: Int32, name: String, bundleID: String? = nil) { self.pid = pid; self.name = name; self.bundleID = bundleID }
    /// By name or bundle identifier, whatever the case.
    public func isCalled(_ word: String) -> Bool { [name, bundleID].contains { $0?.compare(word, options: .caseInsensitive) == .orderedSame } }
}

public struct WindowInfo: Codable, Hashable, Sendable {
    /// `w` and the window's number.
    public var id: String
    public var app: AppInfo
    /// Nil without Accessibility; `VMStatus.unavailable` says why.
    public var title: String?
    /// What the developer calls it; like the title.
    public var identifier: String?
    public var frame: Rect
    /// 0 is a normal window; panels, menus and the Dock are higher.
    public var layer: Int
    public var focused: Bool?
    /// The rectangle around what can be seen of it; nil when nothing can.
    public var visible: Rect?
    /// How much of it can be seen, 0 to 1.
    public var share: Double?
    /// A clear window over all of the screen, such as the Dock's.
    public var overlay: Bool?
    /// False for a window that is minimized, hidden or in another space; nil otherwise.
    public var onScreen: Bool?
    public init(id: String, app: AppInfo, title: String? = nil, frame: Rect, layer: Int, focused: Bool? = nil) {
        self.id = id; self.app = app; self.title = title; self.frame = frame; self.layer = layer; self.focused = focused
    }
}

public struct WindowsRequest: Codable, Sendable {
    /// Also windows that are not on the screen now.
    public var all: Bool?
    public init(all: Bool? = nil) { self.all = all }
}

/// Answer of `windows.list`, front to back.
public struct WindowList: Codable, Sendable {
    public var windows: [WindowInfo]
    public var activeApp: AppInfo?
    public var accessibility: Bool
    /// Running applications with a Dock icon.
    public var apps: [AppInfo]?
    public init(windows: [WindowInfo], activeApp: AppInfo?, accessibility: Bool, apps: [AppInfo]? = nil) {
        self.windows = windows; self.activeApp = activeApp; self.accessibility = accessibility; self.apps = apps
    }
}

public enum EventType: String, Codable, Sendable, CaseIterable {
    case appLaunched = "app.launched", appTerminated = "app.terminated", appActivated = "app.activated"
    case windowOpened = "window.opened", windowClosed = "window.closed", windowMoved = "window.moved", windowResized = "window.resized"
    case windowHidden = "window.hidden", windowShown = "window.shown", windowFocused = "window.focused", windowTitleChanged = "window.title_changed"
    case sheetOpened = "sheet.opened", menuOpened = "menu.opened", menuClosed = "menu.closed"
    case sessionLocked = "session.locked", sessionUnlocked = "session.unlocked"
    case guestConnected = "guest.connected", guestDisconnected = "guest.disconnected", eventsGap = "events.gap"
    /// A person took the VM over in its window, or gave it back.
    case controlTaken = "control.taken", controlReleased = "control.released"
    /// The screen is being recorded; the time of an event minus the time of the start is its place in the film.
    case recordingStarted = "recording.started", recordingStopped = "recording.stopped"
    /// The rules for the network of the VM are others now.
    case networkChanged = "network.changed"
    /// How far an update of macOS is.
    case macosUpdate = "macos.update"
    /// macOS wrote a crash report for an application; `details` tells the cause and the file.
    case appCrashed = "app.crashed"
}

/// An event as the guest sends it.
public struct GuestEvent: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case sls, ax, workspace, diff, host }
    public var type: EventType
    public var source: Source
    public var app: AppInfo?
    public var window: WindowInfo?
    /// For `window.moved` and `window.resized`: the frame before.
    public var from: Rect?
    /// For `window.closed`: false when the window left the screen and nothing could prove it is gone.
    public var confirmed: Bool?
    public var details: String?
    public init(_ type: EventType, source: Source, app: AppInfo? = nil, window: WindowInfo? = nil, from: Rect? = nil, confirmed: Bool? = nil, details: String? = nil) {
        self.type = type; self.source = source; self.app = app; self.window = window; self.from = from; self.confirmed = confirmed; self.details = details
    }
}

extension GuestEvent {
    /// With an end to every text. They come from applications in the VM, and thousands of events are kept.
    public func cut() -> GuestEvent {
        func short(_ s: String, _ most: Int = 1000) -> String { s.utf8.count <= most ? s : String(decoding: s.utf8.prefix(most), as: UTF8.self) + "…" }
        func short(_ a: AppInfo) -> AppInfo { AppInfo(pid: a.pid, name: short(a.name), bundleID: a.bundleID.map { short($0) }) }
        var e = self
        e.app = app.map(short); e.details = details.map { short($0, 4000) }
        if var w = window {
            w.id = short(w.id); w.app = short(w.app); w.title = w.title.map { short($0) }; w.identifier = w.identifier.map { short($0) }
            e.window = w
        }
        return e
    }
}

/// An event as clients read it.
public struct VMEvent: Codable, Equatable, Sendable {
    public var seq: UInt64
    public var ts: Date
    public var event: GuestEvent
    public init(seq: UInt64, ts: Date, event: GuestEvent) { self.seq = seq; self.ts = ts; self.event = event }

    private enum Keys: String, CodingKey { case seq, ts }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        seq = try c.decode(UInt64.self, forKey: .seq)
        ts = try Date(c.decode(String.self, forKey: .ts), strategy: Self.format)
        event = try GuestEvent(from: decoder)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(seq, forKey: .seq); try c.encode(ts.formatted(Self.format), forKey: .ts)
        try event.encode(to: encoder)
    }
    private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
}

public struct EventsRequest: Codable, Sendable {
    /// Cursor of an earlier answer; without it the latest events come.
    public var since: String?
    public var limit: Int?
    public var types: [EventType]?
    public init(since: String? = nil, limit: Int? = nil, types: [EventType]? = nil) { self.since = since; self.limit = limit; self.types = types }
}

public struct EventsPage: Codable, Sendable {
    public var events: [VMEvent]
    public var cursor: String
    /// Matching events after this page.
    public var remaining: Int
    public init(events: [VMEvent], cursor: String, remaining: Int) { self.events = events; self.cursor = cursor; self.remaining = remaining }
}

public struct GuestPart: Codable, Sendable {
    public var version: String
    public var os: String?
    public var user: String?
    public var capabilities: [Capability]
    /// macOS vouched for it that this is the real part of the guest tools. Older ones can't show that.
    public var proven: Bool?
    public init(_ hello: Hello, proven: Bool? = nil) { version = hello.version; os = hello.os; user = hello.user; capabilities = hello.capabilities; self.proven = proven }
    /// Guest tools made before identifiers would leave them out, and the answer would look like a true one.
    public func needIdentifiers() throws {
        guard capabilities.contains(.accessibility), !capabilities.contains(.identifiers) else { return }
        throw ViyError(.toolsOutdated, "The guest tools of this VM (\(version)) don't know identifiers of elements.", hint: "Update them: viy tools update <vm>")
    }
}

/// Answer of `session.get`: who is at the screen, as `viy-guest-daemon` sees it. Without a user nobody is logged in.
public struct ScreenUser: Codable, Equatable, Sendable {
    public var user: String?, locked: Bool?
    public init(user: String? = nil, locked: Bool? = nil) { self.user = user; self.locked = locked }
}

public struct VMStatus: Codable, Sendable {
    public var name: String
    public var state: VMState
    public var display: Rect
    public var screenSource: String?
    /// The parts of the guest tools that are connected: `session`, `root`.
    public var guest: [String: GuestPart] = [:]
    /// False when nobody is logged in, as at the login window; then there are no windows to tell of. Nil when nothing in the VM can tell.
    public var loggedIn: Bool?
    public var accessibility: Bool?
    public var activeApp: AppInfo?
    /// Front to back. Only those of which something can be seen, unless all were asked for.
    public var windows: [WindowInfo]?
    /// Windows on the screen that others cover and that are left out of `windows`.
    public var covered: Int?
    /// Applications with a Dock icon that have finished starting, whether they have windows or not.
    public var apps: [AppInfo]?
    /// A person controls the VM in its window; what others do there is refused.
    public var personInControl: Bool?
    public var windowShown: Bool?
    public var recording: RecordingInfo?
    /// Rules for the network; nil when the VM runs without network control.
    public var network: NetworkRules?
    /// IPv4 address, and who says so. Only when it was asked for.
    public var ip: String?
    public var ipSource: VMAddress.Source?
    /// How far an update of macOS is that goes on there.
    public var updating: String?
    /// It was started into macOS Recovery, where there are no guest tools.
    public var recovery: Bool?
    /// The mouse doesn't reach macOS there, and perhaps the keyboard doesn't either.
    public var inputLost: Bool?
    /// The picture of the screen stands still while macOS there goes on: so many seconds have passed since the last new one. Nil when all
    /// is well, or when nobody can tell.
    public var frozen: Double?
    /// Seconds since anybody but the person at the window did something in the VM.
    public var idle: Double?
    /// Methods for commands that this runner knows, when they were asked for with `methods`. An older one writes a request that it does not
    /// know into its journal as it is, so nobody may try with secrets.
    public var methods: [String]?
    /// Fields that could not be read, with the error code.
    public var unavailable: [String: String] = [:]
    public init(name: String, state: VMState, display: Rect, screenSource: String?) {
        self.name = name; self.state = state; self.display = display; self.screenSource = screenSource
    }
}
