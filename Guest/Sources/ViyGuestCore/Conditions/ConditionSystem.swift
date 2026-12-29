import Foundation
import ViyProtocol

/// The settings of the user at the screen that are conditions, in the words of macOS.
public struct UserSettings: Codable, Equatable, Sendable {
    public var language: UserLanguage?
    /// `light`, `dark`, `auto`.
    public var appearance: String?
    public var accent: Accent?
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
