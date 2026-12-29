import AppKit
import ViyProtocol

/// Key codes of the US layout. What the layout of a VM has is in `Keyboard`.
enum Keymap {
    struct Key: Equatable { var code: UInt16; var shift: Bool; var option = false }

    struct Modifier: Equatable {
        var code: UInt16
        /// The general flag with the bit of the left key, as a real keyboard reports it.
        var flags: UInt
    }

    static let characters: [Character: Key] = {
        let rows: [(String, String, [UInt16])] = [
            ("abcdefghijklmnopqrstuvwxyz", "ABCDEFGHIJKLMNOPQRSTUVWXYZ",
             [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]),
            ("1234567890-=[]\\;',./`", "!@#$%^&*()_+{}|:\"<>?~",
             [18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24, 33, 30, 42, 41, 39, 43, 47, 44, 50]),
        ]
        var map: [Character: Key] = [" ": Key(code: 49, shift: false), "\n": Key(code: 36, shift: false), "\t": Key(code: 48, shift: false)]
        for (plain, shifted, codes) in rows {
            for (c, code) in zip(plain, codes) { map[c] = Key(code: code, shift: false) }
            for (c, code) in zip(shifted, codes) { map[c] = Key(code: code, shift: true) }
        }
        return map
    }()

    static let named: [String: UInt16] = [
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53, "forwarddelete": 117,
        "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]

    static let modifiers: [String: Modifier] = {
        let shift = Modifier(code: 56, flags: NSEvent.ModifierFlags.shift.rawValue | 0x2)
        let control = Modifier(code: 59, flags: NSEvent.ModifierFlags.control.rawValue | 0x1)
        let option = Modifier(code: 58, flags: NSEvent.ModifierFlags.option.rawValue | 0x20)
        let command = Modifier(code: 55, flags: NSEvent.ModifierFlags.command.rawValue | 0x8)
        return ["shift": shift, "ctrl": control, "control": control, "alt": option, "option": option, "opt": option, "cmd": command, "command": command]
    }()
}
