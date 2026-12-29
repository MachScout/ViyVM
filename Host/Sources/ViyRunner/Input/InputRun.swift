import Foundation
import ViyCore
import ViyProtocol

/// Does a list of actions, one after another. Those that depend on what is on the screen look when their turn comes.
@MainActor struct InputRun {
    var plan: InputPlan
    let source: any WaitSource
    /// Sends steps to the VM; throws when a person has taken control.
    let send: ([InputStep]) async throws -> Void
    var interval = 0.1
    /// Seconds for each step in an open or save panel after it is there.
    var panelStep = 8.0
    /// Seconds for a menu to close after a choice in it.
    var menuLimit = 2.0
    /// Remembers for the journal where the actions went.
    var hits: HitLog?

    /// Behind what was asked for before. Nothing may be waited for until the place in the queue is taken, or a later click gets in front of this text.
    func run(_ actions: [InputAction], in queue: ActionQueue) async throws -> InputResult {
        // Bad input is refused at once, not after what is still to be done before it.
        _ = try plan.parts(actions, keysLater: true)
        return try await queue.run { try await run(actions) }
    }

    func run(_ actions: [InputAction]) async throws -> InputResult { var run = self; return try await run.go(actions) }

    /// The layout may have become another one, by an action before or in another window.
    private mutating func readLayout(for actions: [InputAction]) async throws {
        // Guest tools that hang must not hold up every key.
        if !plan.keyboard.unread { plan.keyboard = await source.keyboard() }
        // A password typed with the keys of a guessed layout is a wrong one, and nobody sees it.
        guard let field = actions.compactMap({ if case .secret(_, let f) = $0 { f } else { nil } }).first else { return }
        for _ in 0..<2 where plan.keyboard.unread { plan.keyboard = await source.keyboard() }
        if plan.keyboard.unread { throw ViyError(.timeout, "The guest tools did not tell the keyboard layout of the VM, so the \(field) was not typed.", hint: "The VM may be busy. Try again in a moment.") }
    }

    /// What the layout lacks is refused before anything is done, up to the first action that may choose another layout.
    private func checkKeys(_ actions: [InputAction]) throws {
        for a in actions {
            if a.pressesKeys { _ = try plan.steps([a]) }
            // Without a layout that somebody in the VM tells, it stays that of the US.
            if plan.keyboard.layout != nil, a.mayChooseLayout { return }
        }
    }

    private mutating func go(_ actions: [InputAction]) async throws -> InputResult {
        // Everything that can be checked is checked before anything is done.
        let parts = try plan.parts(actions, keysLater: true)
        if actions.contains(where: \.needsLayout) { try await readLayout(for: actions); try checkKeys(actions) }
        if parts.contains(where: { if case .paste = $0 { true } else { false } }) { try source.canPaste() }
        var steps: [InputResult.Step] = []
        // What the action before a wait causes may come before the wait begins.
        var events = source.events.cursor, network = source.networkCursor
        for i in actions.indices {
            if i > 0, actions[i].needsLayout { try await told(i, actions) { try await readLayout(for: [actions[i]]) } }
            let part = parts[i]
            if case .wait = part {} else { events = source.events.cursor; network = source.networkCursor }
            switch part {
            case .steps(var s):
                if actions[i].pressesKeys { s += try await told(i, actions) { try plan.steps([actions[i]]) } }
                if let hits { try await send([]); await hits.point(actions[i], i + 1, after: i > 0 ? actions[i - 1] : nil, source) }
                try await send(s)
                if actions[i].types, let note = plan.keyboard.note { steps.append(.init(action: i + 1, seconds: 0, note: note)) }
            case .wait(let condition, let ms):
                let step = try await told(i, actions) { try await wait(condition, ms, i, events, network) }
                steps.append(step)
                if let hits, let e = step.found?.element { await hits.ref(e.ref, source, i + 1) }
            case .paste(let text):
                if let hits { try await send([]); await hits.point(actions[i], i + 1, after: i > 0 ? actions[i - 1] : nil, source) }
                if let step = try await told(i, actions, { try await paste(text, i) }) { steps.append(step) }
            case .file(let path, let ms):
                let began = ContinuousClock.now
                try await told(i, actions) { _ = try await choose(path, within: ms.map { Double($0) / 1000 } ?? ElementFinder.limit) }
                steps.append(.init(action: i + 1, seconds: ((began.duration(to: .now) / .seconds(1)) * 100).rounded() / 100, note: "the panel took \(path)"))
            case .element(let target, let ms, let action):
                let found = try await told(i, actions) {
                    // Nothing is sent, but a person in control ends it here too.
                    try await send([])
                    let f = try await ElementFinder(source: source, interval: interval, wheel: { [send, plan] in try await send(plan.wheel($0, $1, down: $2)) }).find(target, within: ms.map { Double($0) / 1000 } ?? ElementFinder.limit)
                    hits?.element(f, i + 1, source)
                    let act = action(f.point.x, f.point.y), menu = await menu(of: f, act), before = source.events.cursor
                    try await send(plan.steps([act]))
                    if let menu { try await closed(menu, since: before) }
                    return f
                }
                steps.append(.init(action: i + 1, seconds: found.seconds, element: found.element))
            }
            hits?.done = i + 1
        }
        return InputResult(steps: steps.isEmpty ? nil : steps)
    }

    /// The window of the menu that this click makes a choice in. An item with more inside keeps its menu open.
    private func menu(of f: ElementFinder.Found, _ a: InputAction) async -> String? {
        guard case .click = a, f.element.role == "MenuItem", !f.element.states.contains("submenu") else { return nil }
        let top = await source.status(brief: false).windows?.first { $0.isVisible && $0.overlay != true && $0.frame.contains(f.point) }
        return top?.isFloating == true ? top?.id : nil
    }

    /// For some tenths of a second after a choice the application is still busy with its menu, and what is done then can be lost:
    /// on a busy macOS 15.6.1 the click on the next menu opened nothing, twice in 14 times. The window of the menu may go a little
    /// earlier than that, and panels of the system don't tell when a menu has closed.
    private func closed(_ menu: String, since cursor: String) async throws {
        let began = ContinuousClock.now
        var gone: ContinuousClock.Instant?
        while began.duration(to: .now) < .seconds(menuLimit), try source.events.page(.init(since: cursor, limit: 1, types: [.menuClosed])).events.isEmpty {
            if let gone { if gone.duration(to: .now) > .milliseconds(300) { return } } else if await source.status(brief: false).windows?.contains(where: { $0.id == menu }) != true { gone = .now }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Seconds for the application to ask for the text. An application that asks later would get what was there before.
    static let pasteLimit = 5.0

    /// Something to tell only when the pasteboard is not as it was, or when nobody knows who read it.
    private func paste(_ text: String, _ i: Int) async throws -> InputResult.Step? {
        // Nothing is sent, but a person in control ends it here too.
        try await send([])
        try await source.lend(text)
        do { try await send(plan.steps([.key("cmd+v")])) } catch { _ = try? await source.takeBack(within: 0); throw error }
        let r = try await source.takeBack(within: Self.pasteLimit)
        guard r.taken != false else {
            throw ViyError(.timeout, "Nothing took the text from the pasteboard in \(ElementFinder.short(Self.pasteLimit)) s, so it was not pasted.", hint: "Is the cursor in a field that takes text? Click it first.")
        }
        let notes = [r.taken == nil ? "whether the text arrived can't be told, because something in the VM reads the pasteboard by itself" : nil,
                     r.restored ? nil : "what was on the pasteboard before is gone"].compactMap { $0 }
        return notes.isEmpty ? nil : .init(action: i + 1, seconds: 0, note: "pasted; " + notes.joined(separator: "; "))
    }

    private func wait(_ c: WaitCondition, _ ms: Int?, _ i: Int, _ events: String, _ network: String?) async throws -> InputResult.Step {
        let limit = ms.map { Double($0) / 1000 } ?? (c.kind == .still ? 5 : 10)
        let r = try await Waiter(source: source, interval: interval).wait(WaitRequest(conditions: [c], timeout: limit, since: events, networkSince: network))
        // Something that never stops, such as a progress bar, must not hold up the rest.
        if c.kind == .still { return .init(action: i + 1, seconds: r.seconds, still: r.satisfied) }
        guard r.satisfied else {
            var now = "", front = ""
            if c.kind == .element, let list = try? await source.elements(ElementsRequest(scope: c.scope, limit: 500, seconds: 2)) {
                now = ElementFinder.instead(of: c.target, list.all, source)
            }
            if c.kind == .command, let s = try? await source.command(CommandRequest(id: c.id!, tail: 1000)) { now = "\n\(s.line)" + (s.lastLines(1000).map { "; the end of its output:\n\($0)" } ?? "; it wrote nothing yet") }
            if let s = r.state {
                if let a = s.activeApp { front = "\nactive: \(a.name)" }
                front += (s.windows ?? []).filter { $0.isVisible && $0.overlay != true && $0.layer >= 0 && !$0.isMenuBarItem }.prefix(6).map { "\n\($0.line)" }.joined()
            }
            throw ViyError(.timeout, "Waited \(ElementFinder.short(limit)) s in vain for: \(c.words)." + now + front)
        }
        return .init(action: i + 1, seconds: r.seconds, found: r.found.first)
    }

    /// Says which of several actions failed, so that nobody does the first ones twice.
    private func told<T>(_ i: Int, _ actions: [InputAction], _ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch var e as ViyError where e.code != .personInControl && actions.count > 1 {
            let before = i == 0 ? "Nothing was done" : i == 1 ? "Action 1 is done" : "Actions 1 to \(i) are done"
            e.message = "Action \(i + 1) of \(actions.count) failed. \(before)\(i + 1 < actions.count ? "; what comes after it was not" + (i == 0 ? " either" : "") : "").\n\(e.message)"
            throw e
        }
    }
}

extension WaitCondition {
    /// For `element`: the same as a click finds.
    var target: ElementTarget { ElementTarget(role: role, name: name, value: value, id: id, row: row) }
}
