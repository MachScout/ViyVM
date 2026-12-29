import Foundation
import ViyProtocol

/// A test before it is written in a language: `SwiftTest` writes it for `ViyTest`.
public struct TestDraft: Equatable, Sendable {
    /// What the test shows, in words: `saves a note`.
    public var name: String
    /// Where it comes from: the VM, its macOS, the client, and the day in seconds since 1970.
    public var vm, os, client: String?
    public var made: Double
    public var image: String?
    /// Needs network control.
    public var network = false
    public var steps: [TestStep] = []

    public init(name: String, vm: String? = nil, os: String? = nil, client: String? = nil, made: Double = 0, image: String? = nil, steps: [TestStep] = []) {
        self.steps = steps; self.name = name; self.vm = vm; self.os = os; self.client = client; self.made = made; self.image = image
    }

    /// Those that say something about the application. Waits that only keep the steps in order are not among them.
    public var expectations: Int { steps.count { if case .expect = $0.act { !$0.onlyWaits } else { false } } }
}

public struct TestStep: Equatable, Sendable {
    /// Nil for a remark alone, where the library has nothing for what was done.
    public var act: TestAct?
    /// For whoever reads the test: why a person has to look here.
    public var note: String?
    /// An expectation that was not asked for: the next keys would come too early without it.
    public var onlyWaits = false
    /// Seconds, when the ten of the library are not enough.
    public var within: Double?
    public init(_ act: TestAct?, note: String? = nil, onlyWaits: Bool = false, within: Double? = nil) { self.act = act; self.note = note; self.onlyWaits = onlyWaits; self.within = within }
}

public enum TestAct: Equatable, Sendable {
    public enum Click: Sendable { case left, double, right }
    /// Name, identifier or path in the VM.
    case launch(String)
    /// Path of an application on this Mac.
    case install(String)
    case copy(from: String, to: String, replace: Bool)
    case permission(PermissionKind, app: String, on: Bool)
    case network(NetworkChange)
    /// Language, clock and so on; the library takes them back after the test.
    case conditions(ConditionChange)
    case click(TestPlace, Click)
    case clickAt(x: Double, y: Double)
    case drag(TestPlace, to: TestPlace)
    case press(TestPlace)
    case set(TestPlace, JSONValue)
    /// In place of what is in the field; without a field where the focus is.
    case enter(String, into: TestPlace?, paste: Bool)
    case credential(account: String, field: String, into: TestPlace?, submit: Bool)
    case keys([String])
    case chooseFile(String)
    /// A line of the shell, or a program with its arguments.
    case run(GuestCommand, asRoot: Bool = false)
    /// In the background; `id` names its output, and `tellsEnd` that something waits for its end.
    case start(GuestCommand, id: String, tellsEnd: Bool, asRoot: Bool = false)
    case expect(TestCheck)
}

/// A command in the VM: a line for the shell, or a program with its arguments.
public enum GuestCommand: Equatable, Sendable { case line(String), program([String]) }

public enum TestCheck: Equatable, Sendable {
    case element(TestPlace, State)
    case window(app: String?, title: String?, id: String?, gone: Bool)
    case app(String, AppState)
    case text(String, in: Rect?, gone: Bool)
    case event(EventType, app: String?, title: String?)
    case connection(String), lookup(String)
    case file(String, gone: Bool)
    case command(String, output: String?)
    /// About a command that `start` began.
    case ended(String), wrote(String, String)

    public enum State: Equatable, Sendable { case exists, gone, focused, value(JSONValue), containing(String) }
    public enum AppState: Sendable { case running, active, gone }
}

public struct TestApp: Equatable, Sendable {
    public var id, name: String?
    public init(id: String?, name: String?) { self.id = id; self.name = name }
    /// Whether somebody who said this meant the application: its name, identifier or path.
    public func isCalled(_ word: String) -> Bool {
        let last = word.contains("/") ? URL(filePath: word).deletingPathExtension().lastPathComponent : word
        return [id, name].contains { $0?.compare(last, options: .caseInsensitive) == .orderedSame }
    }
}

public struct TestWindow: Equatable, Sendable {
    public var id, title: String?
    /// A text in a window that has neither.
    public var text: String?
    /// More than one is so; the one in front is meant.
    public var several = false
    public init(id: String? = nil, title: String? = nil, text: String? = nil, several: Bool = false) { self.id = id; self.title = title; self.text = text; self.several = several }
}

/// Where an element is, the way a test looks for it.
public struct TestPlace: Equatable, Sendable {
    public enum Root: Equatable, Sendable { case screen, app(TestApp), menuBar(TestApp) }
    public var root: Root
    public var window: TestWindow?
    /// A text of the row it is in.
    public var row: String?
    /// Nil when only the identifier is known. For `Window` it is the window itself, for `Row` the row.
    public var role: String?
    public var id, name: String?
    /// `name` is only a part of the name.
    public var part = false
    public var index: Int?
    public init(_ root: Root, window: TestWindow? = nil, row: String? = nil, role: String?, id: String? = nil, name: String? = nil, part: Bool = false, index: Int? = nil) {
        self.root = root; self.window = window; self.row = row; self.role = role; self.id = id; self.name = name; self.part = part; self.index = index
    }

    public var app: TestApp? { switch root { case .app(let a), .menuBar(let a): a; case .screen: nil } }
    var isField: Bool { ["TextField", "SecureTextField", "TextArea", "ComboBox"].contains(role) }
}

extension TestPlace {
    /// From what the runner saw there.
    public init(_ h: JournalHit) {
        let app = TestApp(id: h.app, name: h.appName), known = h.app != nil || h.appName != nil
        var window = h.window.map { TestWindow(id: $0.id, title: $0.title, text: $0.text, several: $0.several == true) }
        // Whether a panel is a sheet or a window depends on the version of macOS, and there is only one.
        if h.window?.panel == true || window == TestWindow() { window = nil }
        let root: Root = switch h.role {
        // Open menus belong to no window and to no application.
        case "MenuItem" where window == nil: .screen
        // An icon in the menu bar has no name here; it belongs to its application.
        case "MenuBarItem" where known && h.name != nil: .menuBar(app)
        default: known && window?.text == nil ? .app(app) : .screen
        }
        self.init(root, window: window, row: h.row, role: h.role, id: h.way == .id ? h.id : nil, name: [.name, .row, .place].contains(h.way) && h.role != "Row" ? h.name : nil, index: h.way == .place ? h.index ?? 0 : nil)
        // The row alone tells enough when it has only one such thing, but its name reads better.
        if h.way == .place, h.row == nil, h.index == nil { index = 0 }
    }

    /// From what a client asked for, when nobody saw the element. A name may be only a part there.
    init(_ t: ElementTarget, app: TestApp?) {
        self.init(app.map(Root.app) ?? .screen, row: t.row, role: t.role ?? (t.row != nil && t.name == nil && t.id == nil ? "Row" : nil), id: t.id, name: t.id == nil ? t.name : nil, part: t.id == nil && t.name != nil)
    }
}
