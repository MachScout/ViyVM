import Foundation
import Testing
import ViyCore
import ViyProtocol

public typealias ElementInfo = ViyProtocol.ElementInfo
public typealias WindowInfo = ViyProtocol.WindowInfo
public typealias AppInfo = ViyProtocol.AppInfo
public typealias Rect = ViyProtocol.Rect
public typealias EventType = ViyProtocol.EventType
public typealias VMEvent = ViyProtocol.VMEvent
public typealias NetworkConnection = ViyProtocol.NetworkConnection
public typealias NetworkLookup = ViyProtocol.NetworkLookup
public typealias NetworkPreset = ViyProtocol.NetworkPreset
public typealias ViyError = ViyProtocol.ViyError

/// Version of macOS: `vm.os >= .v(27)`, `switch vm.os.major { case 13...14: … }`.
public struct OSVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public var major, minor, patch: Int
    public static func v(_ major: Int, _ minor: Int = 0, _ patch: Int = 0) -> OSVersion { OSVersion(major: major, minor: minor, patch: patch) }
    public init(major: Int, minor: Int = 0, patch: Int = 0) { self.major = major; self.minor = minor; self.patch = patch }

    /// From texts such as `13.6` and `27.3.1`.
    public init?(_ text: String) {
        let parts = text.split(separator: ".").map { Int($0) }
        guard (1...3).contains(parts.count), !parts.contains(nil) else { return nil }
        self.init(major: parts[0]!, minor: parts.count > 1 ? parts[1]! : 0, patch: parts.count > 2 ? parts[2]! : 0)
    }
    public static func < (a: OSVersion, b: OSVersion) -> Bool { (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
    public var description: String { patch > 0 ? "\(major).\(minor).\(patch)" : "\(major).\(minor)" }
}

/// Role of an element without "AX". Others than these by their name: `"DisclosureTriangle"`.
public struct Role: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public static let button: Role = "Button", checkBox: Role = "CheckBox", radioButton: Role = "RadioButton", popUpButton: Role = "PopUpButton"
    public static let textField: Role = "TextField", secureTextField: Role = "SecureTextField", textArea: Role = "TextArea", comboBox: Role = "ComboBox"
    public static let text: Role = "StaticText", link: Role = "Link", image: Role = "Image", slider: Role = "Slider", group: Role = "Group"
    public static let menu: Role = "Menu", menuItem: Role = "MenuItem", menuButton: Role = "MenuButton", toolbar: Role = "Toolbar", tabGroup: Role = "TabGroup"
    public static let table: Role = "Table", outline: Role = "Outline", list: Role = "List", row: Role = "Row", cell: Role = "Cell"
    public static let window: Role = "Window", sheet: Role = "Sheet", scrollArea: Role = "ScrollArea", webArea: Role = "WebArea"
}

/// Value of an element: a text, a number, or true and false, which are 1 and 0.
public struct ElementValue: Hashable, Sendable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral, CustomStringConvertible {
    let json: JSONValue
    init(_ json: JSONValue) { self.json = json }
    public init(_ text: String) { json = .string(text) }
    public init(_ number: Int) { json = .int(Int64(number)) }
    public init(_ number: Double) { json = .double(number) }
    public init(_ on: Bool) { json = .int(on ? 1 : 0) }
    public init(stringLiteral value: String) { self.init(value) }
    public init(integerLiteral value: Int) { self.init(value) }
    public init(floatLiteral value: Double) { self.init(value) }
    public init(booleanLiteral value: Bool) { self.init(value) }

    private var number: Double? {
        switch json {
        case .int(let i): Double(i)
        case .double(let d): d
        case .bool(let b): b ? 1 : 0
        default: nil
        }
    }
    func fits(_ v: JSONValue?) -> Bool {
        guard let v else { return json == .string("") }
        if let a = number { return ElementValue(v).number == a }
        return json == v
    }
    public var description: String { json.string.map { "\"\($0)\"" } ?? number.map { $0 == $0.rounded() ? "\(Int($0))" : "\($0)" } ?? "?" }
}

extension ElementInfo {
    /// The value, if it is a text.
    public var text: String? { value?.string }
    /// Of a checkbox, a radio button or a switch.
    public var isOn: Bool? { value.map { ElementValue(1).fits($0) } }
    public var isEnabled: Bool { !states.contains("disabled") }
    public var isFocused: Bool { states.contains("focused") }
    public var isSelected: Bool { states.contains("selected") }

    /// Short, for lists in messages.
    var brief: String {
        func short(_ s: String) -> String { let one = s.replacing("\n", with: "⏎"); return one.count > 60 ? one.prefix(60) + "…" : one }
        var out = [name.map { "\"\(short($0))\"" }, identifier.map { "#\(short($0))" }].compactMap { $0 }
        if let l = label { out.append("label \"\(short(l))\"") }
        if let v = value { out.append("= " + (v.string.map { "\"\(short($0))\"" } ?? "\(ElementValue(v))")) }
        if out.isEmpty { out.append("without a name") }
        if !states.isEmpty { out.append("[\(states.joined(separator: " "))]") }
        return out.joined(separator: " ")
    }
}

/// What a command in the VM left.
public struct Ran: Sendable {
    /// Exit code, or 128 and the number of the signal.
    public var status: Int32
    public var output, errors: String
    public var timedOut: Bool
    /// The question of macOS about the guest tools that the command waited for, in the words on the screen; it was ended because of it.
    public var asked: String?
    /// What to do then, or what else may have been in the way of the command.
    public var hint: String?
}

/// Why a step of a test did not work. It is shown once, on the line of the step.
public struct VMTestError: Error, CustomStringConvertible, LocalizedError {
    public var message: String
    /// The error of ViyVM behind it, if there is one.
    public var cause: ViyError?
    /// The step that did not work.
    public var sourceLocation: SourceLocation?
    public var description: String { message }
    public var errorDescription: String? { message }
}
