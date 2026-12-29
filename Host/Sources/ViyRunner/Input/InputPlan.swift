import AppKit
import ViyProtocol

/// What the virtual keyboard and trackpad do, in order.
enum InputStep: Equatable, Sendable {
    enum Mouse: Equatable, Sendable { case move, down(InputAction.Button), up(InputAction.Button), dragged }
    case key(code: UInt16, down: Bool, flags: UInt)
    case modifier(code: UInt16, flags: UInt)
    case mouse(Mouse, x: Double, y: Double, clicks: Int, flags: UInt)
    /// Pixels, in the sign the guest's setting expects.
    case scroll(x: Double, y: Double, dx: Int32, dy: Int32)
    case pause(ms: Int)
}

/// Turns actions into steps. Everything is checked first: bad input does nothing at all.
struct InputPlan {
    var width: Int
    var height: Int
    var naturalScrolling: Bool
    var keyboard = Keyboard.us

    static let maxActions = 200, maxText = 10_000, maxPaste = 200_000, maxWait = 10_000

    /// What becomes of one action.
    enum Part {
        case steps([InputStep])
        /// With the time in milliseconds, if one was given.
        case wait(WaitCondition, ms: Int?)
        /// Through the guest's pasteboard.
        case paste(String)
        /// In the panel of macOS.
        case file(String, ms: Int?)
        /// The place is only known when the element is found.
        case element(ElementTarget, ms: Int?, then: (_ x: Double, _ y: Double) -> InputAction)
    }

    /// One part for each action. `keysLater`: keys and texts are only checked for what does not depend on the layout, and have no steps of their own yet.
    func parts(_ actions: [InputAction], keysLater: Bool = false) throws -> [Part] {
        guard actions.count <= Self.maxActions else { throw ViyError(.badRequest, "Too many actions: \(actions.count), at most \(Self.maxActions).") }
        var out: [Part] = [], previous: InputAction?
        for a in actions {
            switch a {
            case .waitFor(let c, let ms):
                try Waiter.check(c); try check(ms: ms, c.kind.rawValue)
                out.append(.wait(c, ms: ms))
            case .paste(let text):
                guard (1...Self.maxPaste).contains(text.count) else { throw ViyError(.badRequest, "A text to paste must have 1 to \(Self.maxPaste) characters, not \(text.count).", hint: "Copy a file into the VM instead.") }
                out.append(.paste(text))
            case .chooseFile(let path, let ms):
                try check(ms: ms, "choose_file")
                guard path.hasPrefix("/") || path.hasPrefix("~/"), !path.hasSuffix("/"), path.count <= 1000, !path.contains(where: \.isNewline) else {
                    throw ViyError(.badRequest, "choose_file needs the whole path in the VM, which may start with ~/ and does not end with a slash.")
                }
                out.append(.file(path, ms: ms))
            case .clickElement(let t, let button, let count, let modifiers, let ms):
                try check(t, ms)
                let click = { @Sendable (x: Double, y: Double) in InputAction.click(x: x, y: y, button: button, count: count, modifiers: modifiers) }
                _ = try steps(click(0, 0))
                out.append(.element(t, ms: ms, then: click))
            case .moveTo(let t, let ms):
                try check(t, ms)
                out.append(.element(t, ms: ms) { .move(x: $0, y: $1) })
            default:
                // Save panels run in a process of their own: Select All may get there after the first letters typed behind it.
                var pause: [InputStep] = []
                if a.types, case .key(let k) = previous, k.lowercased().hasPrefix("cmd+") { pause = [.pause(ms: Self.afterShortcut)] }
                if keysLater, a.pressesKeys { try checkForm(a); out.append(.steps(pause)) } else { out.append(.steps(pause + (try steps(a)))) }
            }
            previous = a
        }
        return out
    }

    /// Only for actions that don't depend on what is on the screen.
    func steps(_ actions: [InputAction]) throws -> [InputStep] {
        try parts(actions).flatMap { part in
            guard case .steps(let s) = part else { throw ViyError(.internalError, "This action needs a look at the screen.") }
            return s
        }
    }

    private func checkForm(_ a: InputAction) throws {
        if case .key(let keys) = a {
            let (_, last) = try stroke(keys)
            guard Keymap.named[last] != nil || last.count == 1 else { throw Self.unknownKey(last, keys) }
        }
        if case .type(let text) = a, text.count > Self.maxText { throw ViyError(.badRequest, "Text is longer than \(Self.maxText) characters.") }
    }
    private static func unknownKey(_ key: String, _ keys: String) -> ViyError { ViyError(.badRequest, "Unknown key \"\(key)\" in \"\(keys)\".", hint: "Example: cmd+shift+4, return, f5.") }

    /// What is held, and the key itself.
    private func stroke(_ keys: String) throws -> (held: [Keymap.Modifier], last: String) {
        var parts = keys.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // "cmd++" means Command and the plus key.
        if parts.count > 1, parts.suffix(2) == ["", ""] { parts.removeLast(2); parts.append("+") }
        let last = parts.removeLast()
        return (try parts.map(modifier), last)
    }

    private func check(ms: Int?, _ what: String) throws {
        guard (0...60_000).contains(ms ?? 0) else { throw ViyError(.badRequest, "ms of \(what) must be 0 to 60000.") }
    }
    private func check(_ t: ElementTarget, _ ms: Int?) throws {
        guard !t.isEmpty else { throw ViyError(.badRequest, "element needs ref, role, name, value, id or row.") }
        try check(ms: ms, "an element")
    }
    static let afterShortcut = 150

    private func steps(_ action: InputAction) throws -> [InputStep] {
        switch action {
        case .waitFor, .clickElement, .moveTo, .paste, .chooseFile: throw ViyError(.internalError, "This action needs a look at the screen.")
        case .wait(let ms):
            guard (0...Self.maxWait).contains(ms) else { throw ViyError(.badRequest, "Wait must be 0 to \(Self.maxWait) ms.") }
            return [.pause(ms: ms)]
        case .move(let x, let y):
            try check(x, y)
            return [.mouse(.move, x: x, y: y, clicks: 0, flags: 0), .pause(ms: 60)]
        case .click(let x, let y, let button, let count, let names):
            try check(x, y)
            guard (1...3).contains(count) else { throw ViyError(.badRequest, "Click count must be 1 to 3.") }
            let (press, release, flags) = hold(try names.map(modifier))
            var out: [InputStep] = [.mouse(.move, x: x, y: y, clicks: 0, flags: 0), .pause(ms: 60)] + press
            for n in 1...count {
                out += [.mouse(.down(button), x: x, y: y, clicks: n, flags: flags), .pause(ms: 40),
                        .mouse(.up(button), x: x, y: y, clicks: n, flags: flags), .pause(ms: 60)]
            }
            return out + release
        case .drag(let x, let y, let toX, let toY):
            try check(x, y); try check(toX, toY)
            var out: [InputStep] = [.mouse(.move, x: x, y: y, clicks: 0, flags: 0), .pause(ms: 60), .mouse(.down(.left), x: x, y: y, clicks: 1, flags: 0), .pause(ms: 60)]
            for i in 1...24 {
                let q = Double(i) / 24
                out += [.mouse(.dragged, x: x + (toX - x) * q, y: y + (toY - y) * q, clicks: 1, flags: 0), .pause(ms: 15)]
            }
            return out + [.pause(ms: 60), .mouse(.up(.left), x: toX, y: toY, clicks: 1, flags: 0), .pause(ms: 60)]
        case .scroll(let x, let y, let direction, let amount):
            try check(x, y)
            guard (1...100).contains(amount) else { throw ViyError(.badRequest, "Scroll amount must be 1 to 100.") }
            let by: (x: Int, y: Int) = switch direction { case .down: (0, 10); case .up: (0, -10); case .right: (10, 0); case .left: (-10, 0) }
            return wheel(x, y, Array(repeating: by, count: amount * 4))
        case .key(let keys):
            var (held, last) = try stroke(keys)
            let command = [Keymap.modifiers["cmd"]!, Keymap.modifiers["ctrl"]!].contains { held.contains($0) }
            guard let key = Keymap.named[last].map({ Keymap.Key(code: $0, shift: false) }) ?? (last.count == 1 ? keyboard.key(Character(last), withCommand: command) : nil) else {
                if last.count == 1, keyboard.layout != nil {
                    throw ViyError(.badRequest, "No key has \"\(last)\" on the keyboard layout \(keyboard.name), which is active in the VM.", hint: "Choose another layout there.")
                }
                throw Self.unknownKey(last, keys)
            }
            held += Self.modifiers(of: key).filter { !held.contains($0) }
            return press(key.code, held)
        case .secret(let text, let field):
            // Not which characters are missing, nor how many there are.
            do { return try steps(.type(text)) } catch { throw ViyError(.unmappedCharacter, "The \(field) can't be typed on \(keyboard.words). Nothing was typed.") }
        case .type(let text):
            guard text.count <= Self.maxText else { throw ViyError(.badRequest, "Text is longer than \(Self.maxText) characters.") }
            let unknown = Set(text.filter { keyboard.keys(for: $0) == nil })
            guard unknown.isEmpty else {
                throw ViyError(.unmappedCharacter, "Not on \(keyboard.words): \(unknown.sorted().map(String.init).joined(separator: " ")). Nothing was typed.",
                               hint: #"Paste it: {"action":"paste","text":"…"}"#)
            }
            return text.flatMap { strokes($0)!.flatMap { $0 } }
        }
    }

    /// Turns of ten pixels, as `scroll` has them, and one for the rest. Below zero shows what is above.
    func wheel(_ x: Double, _ y: Double, down pixels: Int) -> [InputStep] {
        let sign = pixels.signum(), rest = pixels % 10
        return wheel(x, y, Array(repeating: (0, 10 * sign), count: abs(pixels) / 10) + (rest == 0 ? [] : [(0, rest)]))
    }

    /// Pixels for each turn. Above zero shows what is below, or on the right.
    private func wheel(_ x: Double, _ y: Double, _ turns: [(x: Int, y: Int)]) -> [InputStep] {
        // With natural scrolling the guest does that for a positive delta.
        let sign = naturalScrolling ? 1 : -1
        return [.mouse(.move, x: x, y: y, clicks: 0, flags: 0), .pause(ms: 80)]
            + turns.flatMap { [.scroll(x: x, y: y, dx: Int32($0.x * sign), dy: Int32($0.y * sign)), .pause(ms: 16)] }
    }

    /// Each key of a character by itself: an accent comes with a key of its own. Nil when the layout does not have it.
    func strokes(_ c: Character) -> [[InputStep]]? { keyboard.keys(for: c)?.map { press($0.code, Self.modifiers(of: $0)) } }

    private func press(_ code: UInt16, _ held: [Keymap.Modifier]) -> [InputStep] {
        let (down, up, flags) = hold(held)
        return down + [.key(code: code, down: true, flags: flags), .pause(ms: 20), .key(code: code, down: false, flags: flags), .pause(ms: 20)] + up
    }

    private static func modifiers(of key: Keymap.Key) -> [Keymap.Modifier] {
        (key.shift ? [Keymap.modifiers["shift"]!] : []) + (key.option ? [Keymap.modifiers["alt"]!] : [])
    }

    private func hold(_ held: [Keymap.Modifier]) -> (press: [InputStep], release: [InputStep], flags: UInt) {
        var flags: UInt = 0, press: [InputStep] = [], release: [InputStep] = []
        for m in held { flags |= m.flags; press += [.modifier(code: m.code, flags: flags), .pause(ms: 35)] }
        let all = flags
        for m in held.reversed() { flags &= ~m.flags; release += [.modifier(code: m.code, flags: flags), .pause(ms: 15)] }
        return (press, release, all)
    }

    private func modifier(_ name: String) throws -> Keymap.Modifier {
        guard let m = Keymap.modifiers[name.lowercased()] else { throw ViyError(.badRequest, "Unknown modifier \"\(name)\".", hint: "Use cmd, shift, ctrl or alt.") }
        return m
    }

    private func check(_ x: Double, _ y: Double) throws {
        guard x >= 0, y >= 0, x < Double(width), y < Double(height) else {
            throw ViyError(.badRequest, "Point \(x), \(y) is outside the \(width)×\(height) screen.")
        }
    }
}

extension InputAction { var types: Bool { switch self { case .type, .secret: true; default: false } } }
