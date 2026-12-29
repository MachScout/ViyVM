import AppKit
import Virtualization
import ViyProtocol

/// Sends steps to the VM's view as if they came from the window, shown or not.
@MainActor final class ViewInput {
    private let view: GuestView
    private let window: NSWindow
    private let width, height: Double
    /// Asked before every step, because typing can take minutes and a person may take control meanwhile.
    var mayAct: () -> Bool = { true }
    private var keys: Set<UInt16> = [], modifiers: Set<UInt16> = [], button: (up: InputStep.Mouse, x: Double, y: Double)?

    init(view: GuestView, window: NSWindow, width: Int, height: Int) { self.view = view; self.window = window; self.width = Double(width); self.height = Double(height) }

    func perform(_ steps: [InputStep]) async throws {
        guard mayAct() else { throw Control.refusal }
        for step in steps {
            guard mayAct() else { throw Control.refusal }
            switch step {
            case .pause(let ms): try await Task.sleep(for: .milliseconds(ms))
            case .key(let code, let down, let flags): key(down ? .keyDown : .keyUp, code, flags)
            case .modifier(let code, let flags): key(.flagsChanged, code, flags)
            case .mouse(let kind, let x, let y, let clicks, let flags): mouse(kind, x, y, clicks, flags)
            case .scroll(let x, let y, let dx, let dy): scroll(x, y, dx, dy)
            }
        }
    }

    /// Releases what an unfinished action still holds down.
    func letGo() {
        for c in keys { key(.keyUp, c, 0) }
        for c in modifiers { key(.flagsChanged, c, 0) }
        if let b = button { mouse(b.up, b.x, b.y, 1, 0) }
    }

    /// A pixel of the guest's screen in the window, whatever size the view has.
    private func place(_ x: Double, _ y: Double) -> NSPoint {
        view.convert(NSPoint(x: x * view.bounds.width / width, y: (height - y) * view.bounds.height / height), to: nil)
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func key(_ type: NSEvent.EventType, _ code: UInt16, _ flags: UInt) {
        guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .init(rawValue: flags), timestamp: now, windowNumber: window.windowNumber,
                                       context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
        switch type {
        case .keyDown: keys.insert(code); view.agent { view.keyDown(with: e) }
        case .keyUp: keys.remove(code); view.agent { view.keyUp(with: e) }
        default:
            if flags == 0 { modifiers = [] } else if modifiers.remove(code) == nil { modifiers.insert(code) }
            view.agent { view.flagsChanged(with: e) }
        }
    }

    private func mouse(_ kind: InputStep.Mouse, _ x: Double, _ y: Double, _ clicks: Int, _ flags: UInt) {
        let type: NSEvent.EventType = switch kind {
        case .move: .mouseMoved
        case .down(.left): .leftMouseDown
        case .down(.right): .rightMouseDown
        case .up(.left): .leftMouseUp
        case .up(.right): .rightMouseUp
        case .dragged: .leftMouseDragged
        }
        switch kind {
        case .down(let b): button = (.up(b), x, y)
        case .up: button = nil
        default: if let b = button { button = (b.up, x, y) }
        }
        var pressure: Float = 0
        if case .down = kind { pressure = 1 }
        guard let e = NSEvent.mouseEvent(with: type, location: place(x, y), modifierFlags: .init(rawValue: flags), timestamp: now,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: pressure) else { return }
        view.agent { switch type {
        case .leftMouseDown: view.mouseDown(with: e)
        case .rightMouseDown: view.rightMouseDown(with: e)
        case .leftMouseUp: view.mouseUp(with: e)
        case .rightMouseUp: view.rightMouseUp(with: e)
        case .leftMouseDragged: view.mouseDragged(with: e)
        default: view.mouseMoved(with: e)
        } }
    }

    private func scroll(_ x: Double, _ y: Double, _ dx: Int32, _ dy: Int32) {
        guard let g = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        let p = window.convertPoint(toScreen: place(x, y))
        g.location = CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.height ?? 0) - p.y)
        g.timestamp = CGEventTimestamp(now * 1e9)
        if let e = NSEvent(cgEvent: g) { view.agent { view.scrollWheel(with: e) } }
    }
}

/// Runs jobs one after another, whoever asks.
@MainActor final class ActionQueue {
    private var last: Task<Void, Never>?
    /// Asked right before each job begins, because it may have waited for minutes. `always` is for jobs that begin also when this throws.
    var mayBegin: () throws -> Void = {}

    func run<T: Sendable>(always: Bool = false, _ job: @escaping @MainActor () async throws -> T) async throws -> T {
        let before = last
        let task = Task { @MainActor in await before?.value; if !always { try mayBegin() }; return try await job() }
        last = Task { _ = try? await task.value }
        return try await task.value
    }
}
