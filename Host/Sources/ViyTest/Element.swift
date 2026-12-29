import Foundation
import Testing
import ViyProtocol

/// Where to look for elements: an application, a window, a group, or the whole machine.
public protocol ElementContainer: Sendable {
    var place: Place { get }
}

/// A way to an element, step by step. Nothing is looked for until somebody works with it.
public struct Place: Sendable {
    enum Root: Sendable { case app(String), menuBar(String), screen }
    let vm: VM
    let root: Root
    var steps: [Criteria] = []

    func adding(_ c: Criteria) -> Element { var p = self; p.steps.append(c); return Element(place: p) }
}

extension ElementContainer {
    /// An element with all of these marks. `name` is the whole name, `containing` a part of it.
    public func element(_ role: Role? = nil, id: String? = nil, name: String? = nil, containing: String? = nil, value: ElementValue? = nil, subrole: String? = nil,
                        where condition: (@Sendable (ElementInfo) -> Bool)? = nil) -> Element {
        place.adding(Criteria(role: role, subrole: subrole, id: id, name: name.map { .whole($0) } ?? containing.map { .part($0) }, value: value, condition: condition))
    }

    public func window(_ title: String? = nil, id: String? = nil, containing: String? = nil) -> Element { element(.window, id: id, name: title, containing: containing) }
    public func window(titled title: String) -> Element { element(.window, name: title) }
    public func button(_ name: String? = nil, id: String? = nil, containing: String? = nil) -> Element { element(.button, id: id, name: name, containing: containing) }
    public func checkBox(_ name: String? = nil, id: String? = nil, containing: String? = nil) -> Element { element(.checkBox, id: id, name: name, containing: containing) }
    public func radioButton(_ name: String? = nil, id: String? = nil, containing: String? = nil) -> Element { element(.radioButton, id: id, name: name, containing: containing) }
    public func popUpButton(_ name: String? = nil, id: String? = nil, containing: String? = nil) -> Element { element(.popUpButton, id: id, name: name, containing: containing) }
    public func menuItem(_ name: String? = nil, id: String? = nil, containing: String? = nil) -> Element { element(.menuItem, id: id, name: name, containing: containing) }
    public func textField(_ name: String? = nil, id: String? = nil, containing: String? = nil) -> Element { element(.textField, id: id, name: name, containing: containing) }
    public func textArea(_ name: String? = nil, id: String? = nil, containing: String? = nil) -> Element { element(.textArea, id: id, name: name, containing: containing) }
    public func link(_ name: String? = nil, id: String? = nil, containing: String? = nil) -> Element { element(.link, id: id, name: name, containing: containing) }
    public func group(_ name: String? = nil, id: String? = nil) -> Element { element(.group, id: id, name: name) }
    /// A row of a table or list by a text in it, whole or a part: `window.row("curl").button("Delete")`. Only rows that can be seen are there.
    public func row(_ text: String? = nil, containing: String? = nil) -> Element { place.adding(Criteria(role: .row, holds: text.map { .whole($0) } ?? containing.map { .part($0) })) }
    /// A label with this text.
    public func text(_ text: String? = nil, id: String? = nil, containing: String? = nil) -> Element { element(.text, id: id, name: text, containing: containing) }
}

extension VM: ElementContainer {
    /// Every application with a window on the screen.
    public var place: Place { Place(vm: self, root: .screen) }

    /// A window of any application, also of the system, with this text somewhere in it.
    public func dialog(containing text: String) -> Element { place.adding(Criteria(role: .window, holds: .part(text))) }
}

/// An application of the machine, running or not.
public struct App: ElementContainer {
    let vm: VM
    /// Its name or bundle identifier.
    public let called: String
    public var place: Place { Place(vm: vm, root: .app(called)) }

    /// Its menus, with the items of closed ones too; the application has to be in front. `menuBar.menuItem("Save…").press()`
    public var menuBar: Element { Place(vm: vm, root: .menuBar(called)).adding(Criteria(role: "MenuBar")) }

    public enum State: Sendable { case running, active, gone
        fileprivate var words: String { switch self { case .running: "is not running"; case .active: "did not come to the front"; case .gone: "is still running" } }
    }
    public func expect(_ state: State, within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            let ok = try await vm.poll(within) { () -> Bool? in
                let s = try await vm.state()
                guard let apps = s.apps else { return nil }
                return switch state {
                case .running: apps.contains { $0.isCalled(called) } ? true : nil
                case .active: s.activeApp?.isCalled(called) == true ? true : nil
                case .gone: apps.contains { $0.isCalled(called) } ? nil : true
                }
            }
            guard ok == nil else { return }
            let apps = try? await vm.state().apps?.map(\.name).joined(separator: ", ")
            throw VMTestError(message: "\(called) \(state.words) after \(seconds(within)). Running: \(apps ?? "?").")
        }
    }

    /// Ends it at once, without questions about unsaved documents.
    public func kill(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            await vm.mark()
            let pids = try await vm.state().apps?.filter { $0.isCalled(called) }.map { "\($0.pid)" } ?? []
            if !pids.isEmpty { _ = try await vm.exec(ExecRequest(command: ["/bin/kill", "-9"] + pids)) }
        }
    }
}

/// An element of an interface, a window too. It is looked for anew each time something is done with it.
public struct Element: ElementContainer, CustomStringConvertible {
    public let place: Place
    var vm: VM { place.vm }

    /// The first of several.
    public var first: Element { self[0] }
    /// One of several, counted from 0.
    public subscript(index: Int) -> Element { var p = place; p.steps[p.steps.count - 1].index = index; return Element(place: p) }

    public var description: String { place.steps.last!.told() }

    // MARK: Finding

    struct Found: Sendable {
        var info: ElementInfo
        /// Outermost first.
        var around: [ElementInfo]
        /// Its menu is open and has to be scrolled to it.
        var hiddenInMenu = false
    }
    enum Look: Sendable {
        case found(Found)
        /// `step` is the one that nothing fits; `near` are others of its kind.
        case none(step: Int, near: [ElementInfo])
        case many(step: Int, [ElementInfo])
        /// A part of the elements is missing, so nothing is certain.
        case partly([String])
        case noApp
    }

    static let limit = 5000

    func look() async throws -> (Look, app: String?) {
        for c in place.steps where c.id?.hasPrefix("_NS:") == true {
            throw VMTestError(message: "macOS made up the identifier \"\(c.id!)\", and it will be another one in another version. Search by role, name or value, or give the element an accessibilityIdentifier.")
        }
        var request = ElementsRequest(identified: true, limit: Self.limit, seconds: 5)
        switch place.root {
        case .app(let a): request.app = a
        case .menuBar: request.scope = .menuBar
        case .screen: request.scope = .screen
        }
        let list = try await vm.elements(request).labelled()
        switch place.root {
        case .app where list.app == nil: return (.noApp, nil)
        case .menuBar(let a) where list.app?.isCalled(a) != true: return (.noApp, nil)
        default: break
        }
        func missing(_ l: ElementList) -> [String] { l.truncated + (l.unresponsive.isEmpty ? [] : ["no_answer"]) }
        let name = list.app?.name, tree = Tree(list.all), lacks = missing(list)
        let all = Self.result(tree, place.steps, 0, lacks, before: [])
        // A window or a group that is found can be read alone, and then it fits.
        guard case .partly = all, place.steps.count > 1 else { return (all, name) }
        for n in stride(from: place.steps.count - 1, to: 0, by: -1) {
            guard case .one(let i) = tree.find(Array(place.steps.prefix(n))) else { continue }
            let part = try await vm.elements(ElementsRequest(ref: tree.elements[i].ref, identified: true, limit: Self.limit, seconds: 5)).labelled()
            return (Self.result(Tree(part.all), place.steps, n, missing(part), before: tree.around(i), from: 0), name)
        }
        return (all, name)
    }

    private static func result(_ tree: Tree, _ steps: [Criteria], _ done: Int, _ lacks: [String], before: [ElementInfo], from: Int? = nil) -> Look {
        guard from == nil || !tree.elements.isEmpty else { return .partly(lacks + ["no_answer"]) }
        switch tree.find(Array(steps.dropFirst(done)), from: from) {
        case .one(let i):
            // One of several was asked for by its place, and those before it are all here.
            guard lacks.isEmpty || steps.last?.index != nil else { return .partly(lacks) }
            return .found(Found(info: tree.elements[i], around: before + tree.around(i), hiddenInMenu: tree.hiddenInMenu(i) != nil))
        case .many(let step, let all): return .many(step: step + done, all.map { tree.elements[$0] })
        case .none(let step, let place):
            guard lacks.isEmpty else { return .partly(lacks) }
            let c = steps[step + done], here = tree.inside(place).map { tree.elements[$0] }
            let near = c.role == nil ? here.filter { $0.identifier != nil } : here.filter(c.hasRole)
            return .none(step: step + done, near: near)
        }
    }

    // MARK: Words

    /// `inside window with id "main" (in TextEdit)`
    private func whereabouts(_ step: Int, _ app: String?) -> String {
        let root = switch place.root {
        case .app(let a): "in \(app ?? a)"
        case .menuBar(let a): "in the menus of \(app ?? a)"
        case .screen: "on the screen"
        }
        let holders = place.steps.prefix(step).reversed().map { $0.told(inside: true) }
        return holders.isEmpty ? root : "inside \(holders.joined(separator: " ← ")) (\(root))"
    }

    func explain(_ look: Look, _ app: String?, after s: Double?) -> String {
        let time = s.map { " after \(seconds($0))" } ?? ""
        func list(_ all: [ElementInfo]) -> String { all.prefix(12).map { $0.brief }.joined(separator: ", ") + (all.count > 12 ? " … \(all.count - 12) more" : "") }
        switch look {
        case .found(let f): return "\(description) is there: \(f.info.brief)."
        case .none(let step, let near):
            let c = place.steps[step]
            var out = "No \(c.told(inside: true)) \(whereabouts(step, app))\(time)."
            if near.isEmpty { out += c.role == nil ? "\nNo elements with identifiers are there." : "\nNo \(c.noun.many) are there." } else {
                out += c.role == nil ? "\nIdentifiers there: \(list(near))" : "\n\(c.noun.many.capitalizedFirst) there: \(list(near))"
            }
            return out
        case .many(let step, let all):
            return "\(place.steps[step].told()): \(all.count) fit \(whereabouts(step, app)). Narrow the search, or take .first or [index].\nThey are: \(list(all))"
        case .partly(let why):
            let silent = why.contains("no_answer") ? " The application did not answer everything, though the library waited longer." : ""
            return "\(description): the list of elements is incomplete (\(Set(why).sorted().joined(separator: ", "))), so there is no certain answer\(time).\(silent) Narrow the search to a window or a group."
        case .noApp:
            if case .menuBar(let a) = place.root { return "\(a) is not in front, so its menus can't be seen." }
            if case .app(let a) = place.root { return "\(a) is not running." }
            return "There is no application."
        }
    }

    /// Looks until exactly one is there and `check` has nothing against it. `check` says what is wrong, and is told when it is the same as in the last look.
    func find(_ within: Double, _ check: (Found, _ before: Found?) async throws -> String? = { _, _ in nil }) async throws -> Found {
        var last: (look: Look, app: String?)?, before: Found?, wrong: String?
        let found = try await vm.poll(within, unsure: { if case .partly = last?.look { true } else { false } }) { () -> Found? in
            let now = try await look()
            last = now
            guard case .found(let f) = now.0 else { before = nil; wrong = nil; return nil }
            wrong = try await check(f, before)
            before = f
            return wrong == nil ? f : nil
        }
        if let found { return found }
        guard let last else { throw VMTestError(message: "\(description): no answer in \(seconds(within)).") }
        if let wrong { throw VMTestError(message: "\(description) \(whereabouts(place.steps.count - 1, last.app)): \(wrong) (waited \(seconds(within))).") }
        throw VMTestError(message: explain(last.look, last.app, after: within))
    }

    // MARK: Reading

    /// What is known of the element, as soon as it is there.
    public func info(within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws -> ElementInfo {
        try await located(sourceLocation) { try await find(within).info }
    }

    /// Everything that fits now, for counting and for lists.
    public func all(sourceLocation: SourceLocation = #_sourceLocation) async throws -> [ElementInfo] {
        try await located(sourceLocation) {
            try await vm.poll(5) {
                let (now, app) = try await look()
                switch now {
                case .found(let f): return [f.info]
                case .many(let step, let all) where step == place.steps.count - 1: return all
                case .none(let step, _) where step == place.steps.count - 1: return []
                // A busy application answers a moment later.
                case .partly: throw ViyError(.timeout, explain(now, app, after: nil))
                default: throw VMTestError(message: explain(now, app, after: nil))
                }
            }!
        }
    }
}
