import ViyProtocol

/// Which keys give which characters in the VM.
struct Keyboard: Equatable, Sendable {
    /// Nil for the US layout that is taken for the one of the VM when nobody there can tell.
    var layout: String?
    var name = "US"
    /// An input method that makes something else of the letters.
    var method: String?
    /// The guest tools should have told the layout and did not.
    var unread = false
    /// Keys to press one after another for a character.
    private var typed: [Character: [Keymap.Key]]
    private var command: [Character: Keymap.Key]

    static let us = Keyboard(typed: Keymap.characters.mapValues { [$0] }, command: Keymap.characters)
    static let doubtful = { var k = us; k.unread = true; return k }()

    private init(typed: [Character: [Keymap.Key]], command: [Character: Keymap.Key]) { self.typed = typed; self.command = command }

    /// Nil when the answer has no keys that can be used. It comes from the VM, so nothing in it is taken for granted.
    init?(_ l: KeyboardLayout) {
        func keys(_ all: [String: [Int]]?) -> [Character: [Keymap.Key]] {
            Dictionary((all ?? [:]).compactMap { s, numbers in
                let keys = numbers.compactMap(KeyboardLayout.Key.init).map { Keymap.Key(code: $0.code, shift: $0.shift, option: $0.option) }
                guard s.count == 1, let c = s.first, (1...2).contains(numbers.count), keys.count == numbers.count else { return nil }
                return (c, keys)
            }) { a, _ in a }
        }
        var typed = keys(l.keys)
        guard !typed.isEmpty else { return nil }
        // These don't depend on the layout.
        for c: Character in [" ", "\n", "\t"] { typed[c] = Keymap.characters[c].map { [$0] } }
        self.init(typed: typed, command: keys(l.command).compactMapValues(\.first))
        layout = l.id; name = String(l.name.prefix(80)); method = l.method.map { String($0.prefix(80)) }
    }

    func keys(for c: Character) -> [Keymap.Key]? { typed[c] }

    /// The key that has this character, for a shortcut or alone.
    func key(_ c: Character, withCommand: Bool) -> Keymap.Key? {
        if withCommand, let k = command[c] { return k }
        guard let k = typed[c], k.count == 1 else { return nil }
        return k[0]
    }

    /// For messages.
    var words: String { layout == nil ? "the US keyboard" : "the keyboard layout \(name), which is active in the VM" }

    /// Something to tell about a text that was typed.
    var note: String? {
        if unread { return "the guest tools did not tell the keyboard layout of the VM, so the keys of the US layout were pressed; look whether the text is right" }
        return method.map { "typed through the input method \($0) of the VM, which may make something else of the text; paste enters it as it is" }
    }
}

extension InputAction {
    /// Presses keys that depend on the keyboard layout.
    var needsLayout: Bool { switch self { case .key, .type, .secret, .paste, .chooseFile: true; default: false } }
    /// Is nothing but such keys.
    var pressesKeys: Bool { switch self { case .key, .type, .secret: true; default: false } }
    /// By a shortcut, in the menu of the layouts, or because macOS keeps one for each document.
    var mayChooseLayout: Bool { switch self { case .type, .secret, .wait, .move, .moveTo, .scroll: false; default: true } }
}
