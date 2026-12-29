import Foundation
import ViyProtocol

/// The settings of the user at the screen that are conditions, in the words of macOS.
public struct UserSettings: Codable, Equatable, Sendable {
    public var language: UserLanguage?
    /// `light`, `dark`, `auto`.
    public var appearance: String?
    public var accent: Accent?
    /// Settings of `TextCorrections` that are there, as they are written; a Mac where nobody touched them has none, and macOS takes them as on.
    public var corrections: [String: JSONValue]?
    public var moreContrast, lessMotion, lessTransparency: Bool?
    /// In the words of macOS: see `TextSize.category`.
    public var textSize: String?
    /// What could not be read or set, and why, by the name of the condition.
    public var problems: [String: String] = [:]
    /// Those that only applications notice which start later.
    public var late: Set<String> = []
    public init() {}

    /// `AppleAccentColor`; a Mac without the key has none, which is something else than not to know it.
    public struct Accent: Codable, Equatable, Sendable {
        public var number: Int?
        public init(number: Int?) { self.number = number }
        public var word: String { AccentColor(number: number)?.rawValue ?? "number \(number ?? 0)" }
    }
    var textWord: String? { textSize.map { TextSize(category: $0)?.rawValue ?? $0 } }
}

/// What macOS makes of typed text, as in System Settings › Keyboard › Edit…
public enum TextCorrections {
    public static let keys = ["NSAutomaticCapitalizationEnabled", "NSAutomaticSpellingCorrectionEnabled", "NSAutomaticPeriodSubstitutionEnabled", "NSAutomaticQuoteSubstitutionEnabled",
                              "NSAutomaticDashSubstitutionEnabled", "NSAutomaticInlinePredictionEnabled", "WebAutomaticSpellingCorrectionEnabled"]
    public static func all(_ on: Bool) -> [String: JSONValue] { Dictionary(uniqueKeysWithValues: keys.map { ($0, .bool(on)) }) }

    /// `defaults write -g … NO` leaves a text there, and macOS takes it as a no. Nil for something that has no such meaning and could not be put back.
    public static func value(_ v: CFPropertyList) -> JSONValue? {
        if CFGetTypeID(v) == CFBooleanGetTypeID() { return .bool(CFBooleanGetValue((v as! CFBoolean))) }
        if let n = v as? NSNumber { return CFNumberIsFloatType(n) ? .double(n.doubleValue) : .int(n.int64Value) }
        return (v as? String).map { .string($0) }
    }
    public static func written(_ v: JSONValue) -> CFPropertyList? {
        switch v { case .bool(let b): b as CFBoolean; case .int(let i): i as CFNumber; case .double(let d): d as CFNumber; case .string(let s): s as CFString; default: nil }
    }
    private static func isOff(_ v: JSONValue?) -> Bool {
        switch v { case .bool(let b)?: !b; case .int(let i)?: i == 0; case .double(let d)?: d == 0; case .string(let s)?: !(s as NSString).boolValue; default: false }
    }
    static func word(_ s: [String: JSONValue]) -> String { let off = keys.count { isOff(s[$0]) }; return off == 0 ? "on" : off == keys.count ? "off" : "partly" }
}

/// What the conditions need of macOS; a made-up one in tests.
public protocol ConditionSystem {
    /// As a new process of the user finds them.
    func userSettings() throws -> UserSettings
    /// Sets those that are there. What did not work is in `problems`.
    func setUser(_ s: UserSettings) throws -> UserSettings
    func timeZone() -> String?
    func setTimeZone(_ name: String) throws
    /// Nil when macOS does not tell.
    func networkTime() -> Bool?
    func setNetworkTime(_ on: Bool) throws
    func clock() -> Double
    func setClock(_ seconds: Double) throws
    /// Changes with every start of macOS.
    func boot() -> String
    /// Puts all settings on the disk: a new process of the user finds only what is there then. False when that is not sure.
    func settle() -> Bool
    var space: SpaceHolder { get }
    func load() -> ConditionMemory
    func save(_ m: ConditionMemory) throws
}

/// What has to be known to take conditions back. Written before a change is made, so that also half of one can be taken back, and after a restart or from a copy of the VM.
public struct ConditionMemory: Codable, Equatable, Sendable {
    /// How it was before the first change; only what was changed.
    public var user = UserSettings()
    public var timeZone: String?
    public var networkTime: Bool?
    /// Seconds between the clock of the VM and the right time; nil when nobody has set it.
    public var ahead: Double?
    /// The language that the session began with, and the start of macOS that this was.
    public var began: UserLanguage?, boot: String?
    public init() {}
}
