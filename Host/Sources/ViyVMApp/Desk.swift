import Observation
import SwiftUI
import ViyCore
import ViyProtocol

/// What the main window shows and asks. The menu bar works on it too.
@MainActor @Observable final class Desk {
    let machines: Machines, questions: Questions
    var sheet: Sheet?
    var selection: String?
    /// Questions before something that can lose work.
    var stopping: Machine?
    var deleting: Machine?
    var forgetting: Machine?
    var tools: Machine?
    var crowded: Machine?
    var discarding: Machine?
    /// The machine whose network window has to come to the front. The main window opens it: only a view can.
    var network: String?

    init(_ machines: Machines, questions: Questions = Questions(), sheet: Sheet? = nil) { self.machines = machines; self.questions = questions; self.sheet = sheet }

    func machine(_ id: String?) -> Machine? { machines.list.first { $0.id == id } }

    /// All that can be done with one machine: the menu bar, the button at the row and its context menu show the same.
    enum Action: CaseIterable { case start, show, hide, pause, resume, stop, save, startFresh, info, configure, network, rules, tools, update, events, copy, move, makeImage, delete }

    func can(_ a: Action, _ m: Machine) -> Bool {
        if a == .info { return true }
        if [.configure, .network, .rules].contains(a) { return m.trouble == nil && !machines.isBuilding(m.name) }
        if m.trouble != nil || machines.isBuilding(m.name) || machines.transfer?.source == m.name { return false }
        return switch a {
        case .start: m.main == .start && !machines.full
        case .show: m.main == .show || m.main == .hide || m.state == .paused
        case .hide: m.main == .hide || m.state == .paused && m.windowShown
        case .pause: m.canStop && m.state != .paused && !m.updating
        case .resume: m.state == .paused
        case .stop, .save, .events: m.canStop
        case .startFresh: m.savedAt != nil && m.isStill && !machines.full
        case .tools: m.state == .guestReady || m.state == .stopped && !machines.full
        // Also while it restarts for an update: to see how far that is.
        case .update: m.state == .guestReady || m.updating && m.canStop
        case .info, .configure, .network, .rules: true
        case .copy, .move, .makeImage, .delete: m.isStill
        }
    }

    func act(_ a: Action, _ m: Machine) {
        guard can(a, m) else { return }
        func run(_ job: @escaping @MainActor () async -> Void) { Task { await job() } }
        switch a {
        case .start: if m.lowSpace { crowded = m } else { run { await self.machines.start(m.name, window: m.needsSetup) } }
        case .show: run { await self.machines.show(m.name) }
        case .hide: run { await self.machines.hide(m.name) }
        case .pause: run { await self.machines.pause(m.name, true) }
        case .resume: run { await self.machines.pause(m.name, false) }
        case .stop: if m.asksBeforeStop { stopping = m } else { run { await self.machines.stop(m.name) } }
        case .save: run { await self.machines.save(m.name) }
        case .startFresh: forgetting = m
        case .info: sheet = .details(m.id)
        case .configure: sheet = .configure(m.name)
        case .network: network = m.name
        case .rules: sheet = .rules(m.name)
        case .tools: if m.state == .guestReady { run { _ = await self.machines.updateTools(m.name) } } else { tools = m }
        case .update: sheet = .update(m.name)
        case .events: run { await self.machines.showEvents(m.name) }
        case .copy: sheet = .copy(m.name)
        case .move: sheet = .move(m.name)
        case .makeImage: sheet = .makeImage(m.name)
        case .delete: deleting = m
        }
    }

    static func title(_ a: Action, _ m: Machine?) -> String {
        switch a {
        case .start: m?.state == .saved ? tr("Continue") : m?.needsSetup == true ? tr("Start Setup") : tr("Start")
        case .show: tr("Show Screen")
        case .hide: tr("Hide Screen")
        case .pause: tr("Pause")
        case .resume: tr("Continue")
        case .stop: tr("Stop…")
        case .save: tr("Save State and Stop")
        case .startFresh: tr("Start Without the Saved State…")
        case .info: tr("Get Info")
        case .configure: tr("Settings…")
        case .network: tr("Network…")
        case .rules: tr("Rules for Agents…")
        case .tools: m?.state == .guestReady ? tr("Update Guest Tools") : tr("Install Guest Tools…")
        case .update: tr("macOS Updates…")
        case .events: tr("Event Log")
        case .copy: tr("Duplicate…")
        case .move: tr("Move…")
        case .makeImage: tr("Create Image…")
        case .delete: tr("Delete…")
        }
    }

    static func shortcut(_ a: Action) -> KeyboardShortcut? {
        switch a {
        case .start: .init("r")
        case .show: .init("o")
        case .info: .init("i")
        case .configure: .init("e")
        case .events: .init("l")
        case .copy: .init("d")
        case .delete: .init(.delete)
        default: nil
        }
    }

    static let groups: [[Action]] = [[.start, .show, .hide, .pause, .resume, .stop, .save, .startFresh], [.info, .configure, .network, .rules, .tools, .update, .events], [.copy, .move, .makeImage], [.delete]]
}

/// The actions of a machine as a menu. Without a machine they are all there and disabled.
struct MachineMenu: View {
    var desk: Desk?
    var machine: Machine?
    var shortcuts = false

    var body: some View {
        ForEach(Desk.groups.indices, id: \.self) { i in
            if i > 0 { Divider() }
            ForEach(Desk.groups[i], id: \.self) { a in
                button(a)
                if a == .network { speed }
            }
        }
    }

    private func button(_ a: Desk.Action) -> some View {
        Button(Desk.title(a, machine), role: a == .delete ? .destructive : nil) { if let desk, let machine { desk.act(a, machine) } }
            .keyboardShortcut(shortcuts ? Desk.shortcut(a) : nil)
            .disabled(desk.flatMap { d in machine.map { !d.can(a, $0) } } ?? true)
    }

    @ViewBuilder private var speed: some View {
        if let desk, let m = machine, let rules = m.network, m.canStop {
            Menu(tr("Network Speed")) {
                item(tr("Usual Speed"), !rules.offline && rules.hasUsualSpeed) { $0.offline = false; $0.delay = 0; $0.loss = 0; $0.down = 0; $0.up = 0 }
                ForEach(NetworkPreset.allCases, id: \.self) { p in item(p.words, !rules.offline && NetworkPreset.of(rules) == p) { $0.offline = false; $0.preset = p }.help(p.help) }
                item(tr("No network"), rules.offline) { $0.offline = true }
                Divider()
                Button(tr("Reset All Rules")) { Task { await desk.machines.setNetwork(m.name) { $0.reset = true } } }.disabled(rules.isEmpty)
            }
        } else { Button(tr("Network Speed")) {}.disabled(true) }
    }

    private func item(_ title: String, _ on: Bool, _ f: @escaping (inout NetworkChange) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { on }, set: { _ in if let desk, let machine { Task { await desk.machines.setNetwork(machine.name, f) } } }))
    }
}

/// The menu bar works on the window with machines only while that window is in front and no sheet covers it.
struct MachineCommands: View {
    @FocusedValue(\.desk) private var front
    var body: some View {
        let desk = front.flatMap { $0.sheet == nil ? $0 : nil }
        MachineMenu(desk: desk, machine: desk?.machine(desk?.selection), shortcuts: true)
    }
}

extension FocusedValues { @Entry var desk: Desk? }
