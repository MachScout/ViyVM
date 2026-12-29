import Carbon
import Foundation
import Testing
import ViyProtocol
@testable import ViyGuestCore

/// With the layouts that macOS brings along; none of them is chosen.
@Suite @MainActor struct KeyTableTests {
    private func table(_ name: String, iso: Bool = false) throws -> KeyTable {
        let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout.\(name)"] as CFDictionary
        let found = TISCreateInputSourceList(filter, true).takeRetainedValue() as! [TISInputSource], source = try #require(found.first)
        let data = Unmanaged<CFData>.fromOpaque(try #require(TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData))).takeUnretainedValue()
        // Stays as long as the process.
        let copy = UnsafeMutablePointer<UInt8>.allocate(capacity: CFDataGetLength(data)); CFDataGetBytes(data, CFRange(location: 0, length: CFDataGetLength(data)), copy)
        // An Apple keyboard of the ANSI kind, and one of the ISO kind.
        return KeyTable(UnsafeRawPointer(copy).assumingMemoryBound(to: UCKeyboardLayout.self), type: iso ? 41 : 40, iso: iso)
    }
    private func key(_ code: UInt16, shift: Bool = false, option: Bool = false) -> Int { KeyboardLayout.Key(code: code, shift: shift, option: option).number }

    @Test func letters() throws {
        let us = try table("US").keys(), german = try table("German").keys(), ukrainian = try table("Ukrainian").keys()
        #expect(us["z"] == [key(6)] && us["y"] == [key(16)] && us["@"] == [key(19, shift: true)])
        #expect(german["z"] == [key(16)] && german["Y"] == [key(6, shift: true)] && german["ö"] == [key(41)] && german["@"] == [key(37, option: true)])
        #expect(ukrainian["\u{444}"] == [key(0)] && ukrainian["a"] == nil)
        // Whatever can be typed on the US layout can be on the German one.
        #expect(us.keys.filter { $0.unicodeScalars.allSatisfy(\.isASCII) && german[$0] == nil }.isEmpty)
    }

    @Test func aDeadKeyComesBeforeItsLetter() throws {
        let french = try table("French").keys(), german = try table("German").keys()
        #expect(french["é"] == [key(19)] && french["û"] == [key(33), key(32)] && german["é"] == [key(24), key(14)])
        // The accent alone: the dead key, then the space.
        #expect(german["^"]?.last == key(49) && german["^"]?.count == 2)
    }

    @Test func shortcutsHaveLatinLetters() throws {
        let u = try table("Ukrainian").command()
        #expect(u["a"] == [key(0)] && u["v"] == [key(9)])
        #expect(try table("German").command()["z"] == [key(16)])
    }

    @Test func noKeyThatTheKeyboardDoesNotHave() throws {
        func has(_ k: [String: [Int]]) -> Bool { k.values.joined().contains { KeyboardLayout.Key($0)?.code == 10 } }
        #expect(try !has(table("German").keys()) && has(table("German", iso: true).keys()))
    }
}
