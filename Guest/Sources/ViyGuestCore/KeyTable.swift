import Carbon
import Foundation
import ViyProtocol

/// What the keys of a layout give, asked of macOS key by key.
public struct KeyTable {
    /// The keys with characters on them. Those of the number block type the same characters again.
    /// 10 is the key that only keyboards of the ISO kind have beside the left Shift.
    private static let codes: [UInt16] = Array(0...9) + Array(11...35) + [37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 50]
    private let layout: UnsafePointer<UCKeyboardLayout>, type: UInt32, codes: [UInt16]

    /// `type` is the kind of the keyboard, as `LMGetKbdType` tells it.
    public init(_ layout: UnsafePointer<UCKeyboardLayout>, type: UInt32, iso: Bool) {
        self.layout = layout; self.type = type; codes = Self.codes + (iso ? [10] : [])
    }

    private func press(_ code: UInt16, _ held: Int, _ dead: inout UInt32) -> String {
        var out = [UniChar](repeating: 0, count: 8), n = 0
        guard UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), UInt32(held >> 8) & 0xFF, type, 0, &dead, out.count, &n, &out) == noErr else { return "" }
        return String(decoding: out.prefix(n), as: UTF16.self)
    }

    /// One character that can be seen, or a space.
    private static func usable(_ s: String) -> Bool { s.count == 1 && s.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FE).contains($0.value) } }

    /// The simplest way to each character: a single key before two, and as little held as possible.
    public func keys() -> [String: [Int]] {
        let held = [0, shiftKey, optionKey, shiftKey | optionKey]
        func number(_ code: UInt16, _ h: Int) -> Int { KeyboardLayout.Key(code: code, shift: h & shiftKey != 0, option: h & optionKey != 0).number }
        var out: [String: [Int]] = [:], waiting: [(first: Int, state: UInt32)] = []
        for h in held {
            for code in codes {
                var dead: UInt32 = 0
                let s = press(code, h, &dead)
                if dead != 0 { waiting.append((number(code, h), dead)) } else if Self.usable(s), out[s] == nil { out[s] = [number(code, h)] }
            }
        }
        for (first, state) in waiting {
            // The space gives the accent alone.
            for (code, h) in [(UInt16(kVK_Space), 0)] + [0, shiftKey].flatMap({ h in codes.map { ($0, h) } }) {
                var dead = state
                let s = press(code, h, &dead)
                // Without a letter for both, two characters come. The lower half is what still waits; the upper one only tells what has been.
                if dead & 0xFFFF == 0, Self.usable(s), out[s] == nil { out[s] = [first, number(code, h)] }
            }
        }
        return out
    }

    /// Those pressed with Command.
    public func command() -> [String: [Int]] {
        var out: [String: [Int]] = [:]
        for h in [cmdKey, cmdKey | shiftKey] {
            for code in codes {
                var dead: UInt32 = 0
                let s = press(code, h, &dead)
                if dead == 0, Self.usable(s), out[s] == nil { out[s] = [KeyboardLayout.Key(code: code, shift: h & shiftKey != 0).number] }
            }
        }
        return out
    }
}
