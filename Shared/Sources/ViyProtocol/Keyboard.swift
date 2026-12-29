import Foundation

extension Capability { public static let keyboard = Capability(rawValue: "keyboard.v1") }

/// `keyboard.get`. With the layout that the host has already, its keys are left out of the answer.
public struct KeyboardRequest: Codable, Sendable {
    public var known: String?
    public init(known: String? = nil) { self.known = known }
}

/// The keyboard layout that is active in the VM, and what its keys give.
public struct KeyboardLayout: Codable, Equatable, Sendable {
    /// Such as `com.apple.keylayout.German`.
    public var id: String
    /// As macOS shows it, in the language of the user.
    public var name: String
    /// An input method, such as one for Japanese, that makes something else of the letters that are typed.
    public var method: String?
    /// For each character the keys to press one after another: more than one when the first is a dead key. See `Key`.
    public var keys: [String: [Int]]?
    /// The same for a key that is pressed with Command. Layouts for other alphabets have Latin letters there.
    public var command: [String: [Int]]?
    public init(id: String, name: String, method: String? = nil, keys: [String: [Int]]? = nil, command: [String: [Int]]? = nil) {
        self.id = id; self.name = name; self.method = method; self.keys = keys; self.command = command
    }

    /// A key and what is held with it, as one number: the layout goes over the link with some hundreds of them.
    public struct Key: Hashable, Sendable {
        public var code: UInt16, shift, option: Bool
        public init(code: UInt16, shift: Bool = false, option: Bool = false) { self.code = code; self.shift = shift; self.option = option }
        public init?(_ number: Int) {
            guard (0..<0x400).contains(number), number & 0x80 == 0 else { return nil }
            code = UInt16(number & 0x7F); shift = number & 0x100 != 0; option = number & 0x200 != 0
        }
        public var number: Int { Int(code) | (shift ? 0x100 : 0) | (option ? 0x200 : 0) }
    }
}
