import Carbon
import ViyGuestCore
import ViyProtocol

/// Answers `keyboard.get`: which layout is active, and what its keys give.
@MainActor enum Keyboard {
    static func get(_ r: KeyboardRequest) throws -> KeyboardLayout {
        func text(_ s: TISInputSource, _ key: CFString) -> String? { TISGetInputSourceProperty(s, key).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } }
        guard let layout = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let id = text(layout, kTISPropertyInputSourceID),
              let data = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData) else { throw ViyError(.internalError, "macOS does not tell its keyboard layout.") }
        var out = KeyboardLayout(id: id, name: text(layout, kTISPropertyLocalizedName) ?? id)
        if let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), text(source, kTISPropertyInputSourceType) != kTISTypeKeyboardLayout as String,
           // The mode of an input method in which letters stay what they are.
           text(source, kTISPropertyInputModeID) != "com.apple.inputmethod.Roman" { out.method = text(source, kTISPropertyLocalizedName) ?? text(source, kTISPropertyInputSourceID) ?? "?" }
        if r.known == id { return out }
        let bytes = Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue(), type = LMGetKbdType()
        let iso = KBGetLayoutType(Int16(type)) == PhysicalKeyboardLayoutType(kKeyboardISO)
        guard let start = CFDataGetBytePtr(bytes) else { throw ViyError(.internalError, "macOS does not tell the keys of \(out.name).") }
        start.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) {
            let table = KeyTable($0, type: UInt32(type), iso: iso)
            out.keys = table.keys(); out.command = table.command()
        }
        return out
    }
}
