import AppKit
import Virtualization

/// The VM's screen. A person's events reach the guest only while `personMay` is true; input for agents comes through `agent`.
@MainActor final class GuestView: VZVirtualMachineView {
    var personMay = false { didSet { if !personMay { letGo() }; window?.invalidateCursorRects(for: self) } }
    /// A click or a key of a person who only watches.
    var onRefused: () -> Void = {}
    var onPerson: () -> Void = {}
    /// Control–Option–Escape gives control back, also when all other shortcuts go to the guest.
    var onEscape: () -> Void = {}

    private var fromAgent = false
    private var keys: Set<UInt16> = [], modifiers: Set<UInt16> = [], buttons: Set<Int> = []

    func agent(_ event: () -> Void) { fromAgent = true; defer { fromAgent = false }; event() }

    static func isEscape(_ e: NSEvent) -> Bool {
        e.type == .keyDown && e.keyCode == 53 && e.modifierFlags.intersection([.control, .option, .command, .shift]) == [.control, .option]
    }

    private func pass(_ e: NSEvent, telling: Bool = false, _ go: () -> Void) {
        if fromAgent { return go() }
        guard personMay else { if telling { onRefused() }; return }
        if Self.isEscape(e) { return onEscape() }
        onPerson()
        switch e.type {
        case .keyDown: keys.insert(e.keyCode)
        case .keyUp: keys.remove(e.keyCode)
        // Caps Lock is a state, not a held key.
        case .flagsChanged where e.keyCode != 57: if modifiers.remove(e.keyCode) == nil { modifiers.insert(e.keyCode) }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: buttons.insert(e.buttonNumber)
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: buttons.remove(e.buttonNumber)
        default: break
        }
        go()
    }

    /// Nothing the person held down may stay down in the guest.
    private func letGo() {
        let time = ProcessInfo.processInfo.systemUptime, number = window?.windowNumber ?? 0
        func key(_ type: NSEvent.EventType, _ code: UInt16) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: time, windowNumber: number, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
        }
        func mouse(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: window?.mouseLocationOutsideOfEventStream ?? .zero, modifierFlags: [], timestamp: time, windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        }
        agent {
            for c in keys { if let e = key(.keyUp, c) { super.keyUp(with: e) } }
            for c in modifiers { if let e = key(.flagsChanged, c) { super.flagsChanged(with: e) } }
            if buttons.contains(0), let e = mouse(.leftMouseUp) { super.mouseUp(with: e) }
            if buttons.contains(1), let e = mouse(.rightMouseUp) { super.rightMouseUp(with: e) }
        }
        keys = []; modifiers = []; buttons = []
    }

    // Inner views would otherwise get a click first.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point).map { personMay ? $0 : self } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard personMay, window?.firstResponder === self else { return false }
        if Self.isEscape(e) { onEscape(); return true }
        // Shortcuts belong to the guest while the person controls it, Cmd+Q included.
        if !super.performKeyEquivalent(with: e) { keyDown(with: e) }
        return true
    }

    override func keyDown(with e: NSEvent) { pass(e, telling: true) { super.keyDown(with: e) } }
    override func keyUp(with e: NSEvent) { pass(e) { super.keyUp(with: e) } }
    override func flagsChanged(with e: NSEvent) { pass(e) { super.flagsChanged(with: e) } }
    override func mouseDown(with e: NSEvent) { pass(e, telling: true) { super.mouseDown(with: e) } }
    override func mouseUp(with e: NSEvent) { pass(e) { super.mouseUp(with: e) } }
    override func mouseDragged(with e: NSEvent) { pass(e) { super.mouseDragged(with: e) } }
    override func rightMouseDown(with e: NSEvent) { pass(e, telling: true) { super.rightMouseDown(with: e) } }
    override func rightMouseUp(with e: NSEvent) { pass(e) { super.rightMouseUp(with: e) } }
    override func rightMouseDragged(with e: NSEvent) { pass(e) { super.rightMouseDragged(with: e) } }
    override func otherMouseDown(with e: NSEvent) { pass(e, telling: true) { super.otherMouseDown(with: e) } }
    override func otherMouseUp(with e: NSEvent) { pass(e) { super.otherMouseUp(with: e) } }
    override func otherMouseDragged(with e: NSEvent) { pass(e) { super.otherMouseDragged(with: e) } }
    override func mouseMoved(with e: NSEvent) { pass(e) { super.mouseMoved(with: e) } }
    override func mouseEntered(with e: NSEvent) { pass(e) { super.mouseEntered(with: e) } }
    override func mouseExited(with e: NSEvent) { pass(e) { super.mouseExited(with: e) } }
    override func cursorUpdate(with e: NSEvent) { pass(e) { super.cursorUpdate(with: e) } }
    override func scrollWheel(with e: NSEvent) { pass(e) { super.scrollWheel(with: e) } }
    override func magnify(with e: NSEvent) { pass(e) { super.magnify(with: e) } }
    override func smartMagnify(with e: NSEvent) { pass(e) { super.smartMagnify(with: e) } }
    override func rotate(with e: NSEvent) { pass(e) { super.rotate(with: e) } }
    override func swipe(with e: NSEvent) { pass(e) { super.swipe(with: e) } }
    override func quickLook(with e: NSEvent) { pass(e) { super.quickLook(with: e) } }
    override func pressureChange(with e: NSEvent) { pass(e) { super.pressureChange(with: e) } }
    override func beginGesture(with e: NSEvent) { pass(e) { super.beginGesture(with: e) } }
    override func endGesture(with e: NSEvent) { pass(e) { super.endGesture(with: e) } }
    override func touchesBegan(with e: NSEvent) { pass(e) { super.touchesBegan(with: e) } }
    override func touchesMoved(with e: NSEvent) { pass(e) { super.touchesMoved(with: e) } }
    override func touchesEnded(with e: NSEvent) { pass(e) { super.touchesEnded(with: e) } }
    override func touchesCancelled(with e: NSEvent) { pass(e) { super.touchesCancelled(with: e) } }
}
