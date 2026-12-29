import Foundation
import Testing
import ViyCore
import ViyProtocol

extension Element {
    // MARK: Mouse and keyboard

    public func click(within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws { try await click(.left, 1, within, sourceLocation) }
    public func doubleClick(within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws { try await click(.left, 2, within, sourceLocation) }
    public func rightClick(within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws { try await click(.right, 1, within, sourceLocation) }

    private func click(_ button: InputAction.Button, _ count: Int, _ within: Double, _ place: SourceLocation) async throws {
        try await located(place) {
            let t = try await ready(within, inMenu: true), p = t.point
            // The click by element scrolls a menu that goes on beyond its edge, and waits until the menu has closed after the choice.
            let byElement = t.found.hiddenInMenu || t.found.info.role == "MenuItem"
            try await vm.input([byElement ? .clickElement(ElementTarget(ref: t.found.info.ref, scope: .screen), button: button, count: count) : .click(x: p.x, y: p.y, button: button, count: count)])
        }
    }

    /// Drags it onto another element.
    public func drag(to other: Element, within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            let a = try await ready(within).point, b = try await other.ready(within).point
            try await vm.input([.drag(x: a.x, y: a.y, toX: b.x, toY: b.y)])
        }
    }

    /// Clicks the field and types with the keyboard, in place of what is there; with `append` after it.
    /// Only what the keyboard layout that is active in the VM has; for the rest there are `paste` and `set`.
    /// When none of the text came, or only its end, it is typed once more, and the output of the tests says so.
    public func type(_ text: String, append: Bool = false, within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            let field = try await focus(within)
            let actions: [InputAction] = [.key(append ? "cmd+down" : "cmd+a")] + (text.isEmpty ? append ? [] : [.key("delete")] : [.type(text)])
            try await vm.input(actions)
            // What is typed after other text, or ends with Return, can't be typed twice.
            guard !append, !text.isEmpty, !text.contains(where: { $0.isNewline || $0 == "\t" }), !field.states.contains("secure"), try await isLost(text, field) else { return }
            say("\(description): the typed text was lost, because the application did not take keys yet; typing it once more")
            try await vm.input(actions)
        }
    }

    /// Clicks the field and pastes the text with Cmd+V, in place of what is there; with `append` after it. Any language, and long texts at once.
    /// The pasteboard of the VM gets back what it held.
    public func paste(_ text: String, append: Bool = false, within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            try await focus(within)
            try await vm.input([.key(append ? "cmd+down" : "cmd+a"), .paste(text)])
        }
    }

    /// A field may have the focus a moment before its window takes keys: then nothing comes, or only the end.
    /// A field that changes what is typed into it, as for phone numbers, has lost nothing.
    private func isLost(_ text: String, _ field: ElementInfo) async throws -> Bool {
        let before = field.value?.string ?? ""
        let came = try await vm.poll(2) { () -> Bool? in
            let info: ElementInfo?
            do { info = try await vm.elements(ElementsRequest(ref: field.ref, depth: 0, limit: 5)).all.first } catch let e as ViyError where e.code == .staleRef { return true }
            guard let info else { return true }
            let now = info.value?.string ?? ""
            if now == text || now.contains(text) && !before.contains(text) { return true }
            return now.isEmpty || now == before || text.hasPrefix(now) || text.hasSuffix(now) ? nil : true
        }
        return came == nil
    }

    /// Types a value of the Keychain into the field, without telling it to the test.
    public func typeCredential(_ account: String, _ field: VM.CredentialField, submit: Bool = false, within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) {
            let ref = try await focus(within).ref
            try await vm.typeCredential(account, field, ref: ref, submit: submit)
        }
    }

    @discardableResult
    private func focus(_ within: Double) async throws -> ElementInfo {
        let target = try await ready(within), info = target.found.info, ref = info.ref
        if info.isFocused { return info }
        try await vm.input([.click(x: target.point.x, y: target.point.y)])
        // By its ref: a search by the value or by a condition may not fit any more.
        func focused() async throws -> Bool? {
            try await vm.elements(ElementsRequest(ref: ref, depth: 5, limit: 50)).all.contains(where: \.isFocused) ? true : nil
        }
        if try await vm.poll(1.5, focused) == true { return info }
        _ = try? await vm.runner.call("vm.element_action", ElementActionRequest(ref: ref, action: .focus))
        guard try await vm.poll(1.5, focused) == true else { throw VMTestError(message: "\(description): the field did not get the focus after a click, so nothing was typed.") }
        return info
    }

    // MARK: Accessibility

    /// Presses it through Accessibility: works when something covers it, and tells less about what a person can do.
    public func press(within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await act(.press, nil, within) }
    }

    /// Sets the value through Accessibility: any language, and also sliders.
    public func set(_ value: ElementValue, within: Double = 10, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await act(.setValue, value.json, within) }
    }

    private func act(_ action: ElementAction, _ value: JSONValue?, _ within: Double) async throws {
        // An element that turned into another one between the look and the action is looked for again.
        let done = try await vm.poll(within) { () -> Bool? in
            let f = try await find(within) { f, _ in f.info.isEnabled ? nil : "is still disabled" }
            await vm.mark()
            do { _ = try await vm.runner.call("vm.element_action", ElementActionRequest(ref: f.info.ref, action: action, value: value)) } catch let e as ViyError where e.code == .actionUnsupported {
                throw VMTestError(message: "\(description) can't do this through Accessibility (\(action.rawValue)). It can: \(f.info.actions.isEmpty ? "nothing" : f.info.actions.joined(separator: ", ")).", cause: e)
            }
            return true
        }
        if done == nil { throw VMTestError(message: "\(description): the action \(action.rawValue) did not work in \(seconds(within)).") }
    }

    // MARK: Ready for the mouse

    struct Target: Sendable { var found: Found; var point: (x: Double, y: Double) }

    /// Waits until a person could click it: it is there, enabled, at rest, and nothing covers it.
    /// With `inMenu` also when its menu has to be scrolled to it first; then the point says nothing.
    func ready(_ within: Double, inMenu: Bool = false) async throws -> Target {
        var scrolled = (ref: "", times: 0), point = (x: 0.0, y: 0.0)
        let f = try await find(within) { f, before in
            guard f.info.isEnabled else { return "is still disabled" }
            guard let frame = f.info.frame, frame.width > 0, frame.height > 0 else { return "has no place on the screen" }
            // A menu, a window or a sheet that is opening still moves.
            guard let before else { return "has only just appeared" }
            guard before.info.ref == f.info.ref, before.info.frame == frame else { return "is still moving" }
            if f.hiddenInMenu { return inMenu ? nil : "lies outside the visible part of its menu" }
            let state = try await vm.state()
            guard let p = f.info.visiblePoint(in: f.around, on: state.display) else {
                // The guest also finds a way through the scroll areas around it.
                if scrolled.ref != f.info.ref { scrolled = (f.info.ref, 0) }
                // A long list may need more than one turn, as for a click by element.
                if scrolled.times < 3, f.info.actions.contains(ElementAction.scrollToVisible.rawValue) || f.around.contains(where: { $0.role == "ScrollArea" }) {
                    scrolled.times += 1
                    _ = try? await vm.runner.call("vm.element_action", ElementActionRequest(ref: f.info.ref, action: .scrollToVisible))
                }
                return "lies outside the visible part"
            }
            point = p
            return Self.cover(at: p, f, state.windows ?? [])
        }
        return Target(found: f, point: point)
    }

    /// What lies over the element at a point; nil when nothing does. `windows` are front to back.
    static func cover(at p: (x: Double, y: Double), _ f: Found, _ windows: [WindowInfo]) -> String? {
        switch f.info.cover(at: p, in: f.around, windows) {
        case .none: nil
        // The menu bar is not among the windows.
        case .noWindow: f.around.contains(where: \.isWindow) || f.info.isWindow ? "there is no window at this place" : nil
        case .window(let top): "is covered by a window of \(top.app.name)" + (top.title.map { $0.isEmpty ? "" : " \"\($0)\"" } ?? "")
        }
    }
}
