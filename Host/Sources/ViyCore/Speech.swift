import Foundation
import Observation
import Synchronization

public enum Language: String, CaseIterable, Sendable { case uk, en }

/// The text in the chosen language. `%1`, `%2` stand for what is put in.
public func tr(_ english: String, _ parts: Any...) -> String { Speech.text(english, parts, in: Speech.shared.language) }

/// The language of ViyVM.app and of the windows of VMs. Views that call `tr` are drawn again when it changes.
public final class Speech: Observable, Sendable {
    public enum Choice: String, CaseIterable, Codable, Sendable { case system, uk, en }

    public static let shared = Speech()
    private let registrar = ObservationRegistrar()
    private let state: Mutex<(choice: Choice, language: Language)>

    init(_ choice: Choice = Preferences.read().language ?? .system) { state = Mutex((choice, Self.language(for: choice))) }

    /// For tests, which run side by side.
    @TaskLocal static var fixed: Language?
    public static func test<T>(in l: Language, _ body: () throws -> T) rethrows -> T { try $fixed.withValue(l, operation: body) }

    public var language: Language { if let l = Self.fixed { return l }; registrar.access(self, keyPath: \.language); return state.withLock { $0.language } }
    /// Setting it changes only this process; `choose` also tells the others.
    public var choice: Choice {
        get { registrar.access(self, keyPath: \.choice); return state.withLock { $0.choice } }
        set {
            registrar.withMutation(of: self, keyPath: \.choice) {
                registrar.withMutation(of: self, keyPath: \.language) { state.withLock { $0 = (newValue, Self.language(for: newValue)) } }
            }
        }
    }

    static func language(for choice: Choice, system: [String] = systemLanguages) -> Language {
        switch choice { case .uk: .uk; case .en: .en; case .system: system.first?.hasPrefix("uk") == true ? .uk : .en }
    }
    /// Those of the whole Mac: the ones of this program can be replaced by the choice made here.
    static var systemLanguages: [String] {
        CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? Locale.preferredLanguages
    }

    static func text(_ english: String, _ parts: [Any], in language: Language) -> String {
        let text = language == .en ? english : Words.uk[english] ?? english
        guard !parts.isEmpty else { return text }
        var out = "", rest = text[...]
        // Once from left to right, so that a `%1` inside of what is put in stays as it is.
        while let i = rest.firstIndex(of: "%") {
            out += rest[..<i]; rest = rest[rest.index(after: i)...]
            if let n = rest.first?.wholeNumberValue, parts.indices.contains(n - 1) { out += "\(parts[n - 1])"; rest.removeFirst() } else { out += "%" }
        }
        return out + rest
    }

    // MARK: Dates and sizes

    /// The rules of this Mac in the chosen language.
    public static var locale: Locale {
        var c = Locale.Components(locale: .current)
        c.languageComponents = .init(languageCode: .init(shared.language.rawValue))
        return Locale(components: c)
    }
    public static func date(_ d: Date) -> String { d.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale)) }
    public static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file).locale(locale)) }

    // MARK: Other processes

    private static let changed = Notification.Name("com.machscout.viyvm.language")

    /// Remembers the choice; the app and the windows of running VMs follow at once.
    public static func choose(_ choice: Choice) throws {
        try Preferences.update { $0.language = choice == .system ? nil : choice }
        shared.choice = choice
        DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil, deliverImmediately: true)
    }

    @MainActor public static func listen(_ then: @escaping @MainActor () -> Void = {}) {
        DistributedNotificationCenter.default().addObserver(forName: changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let now = Preferences.read().language ?? .system
                if now != shared.choice { shared.choice = now }
                then()
            }
        }
    }
}
