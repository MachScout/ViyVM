import Foundation
import ViyGuestCore
import ViyProtocol

/// Language and look of the user, from a process in their session. Everything without a public call is looked up at run time; whether it
/// works is not believed but read again by another process, and what does not work is told.
///
/// Contrast, motion, transparency and text size are only read here: see `ConditionName.inSettings`.
enum UserLook {
    private typealias Get = @convention(c) () -> Bool
    private typealias Put = @convention(c) (Bool) -> Void
    private static var any: CFString { kCFPreferencesAnyApplication }
    private static let silent = "this macOS does not tell how it is now, so it could not be taken back and was left alone"

    nonisolated(unsafe) private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
    nonisolated(unsafe) private static let services = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW)
    private static func find<T>(_ library: UnsafeMutableRawPointer?, _ name: String, _: T.Type) -> T? { library.flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: T.self) } }

    private static func value(_ key: String, _ app: CFString) -> CFPropertyList? { CFPreferencesCopyValue(key as CFString, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) }
    private static func write(_ key: String, _ v: CFPropertyList?, _ app: CFString) -> Bool {
        CFPreferencesSetValue(key as CFString, v, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    // Name and the part of the names of the calls in HIServices.
    private static var switches: [(name: ConditionName, call: String, path: WritableKeyPath<UserSettings, Bool?>)] { [
        (.moreContrast, "IncreaseContrast", \.moreContrast), (.lessMotion, "ReduceMotion", \.lessMotion), (.lessTransparency, "ReduceTransparency", \.lessTransparency),
    ] }

    // MARK: Reading

    static func read() -> UserSettings {
        var s = UserSettings()
        s.language = UserLanguage(languages: value("AppleLanguages", any) as? [String] ?? [], locale: value("AppleLocale", any) as? String ?? "")
        s.accent = .init(number: (value("AppleAccentColor", any) as? NSNumber)?.intValue)
        let there = TextCorrections.keys.compactMap { k in value(k, any).map { (k, TextCorrections.value($0)) } }
        if let odd = there.first(where: { $0.1 == nil }) { s.problems[ConditionName.textCorrections.rawValue] = "\(odd.0) has a value that could not be put back, so nothing was changed" }
        else { s.corrections = Dictionary(uniqueKeysWithValues: there.map { ($0.0, $0.1!) }) }
        if let dark = find(skyLight, "SLSGetAppearanceThemeLegacy", Get.self) {
            s.appearance = find(skyLight, "SLSGetAppearanceThemeSwitchesAutomatically", Get.self)?() == true ? "auto" : dark() ? "dark" : "light"
        } else { s.problems[ConditionName.appearance.rawValue] = silent }
        for w in switches {
            if let get = find(services, "_AXInterfaceGet\(w.call)Enabled", Get.self) { s[keyPath: w.path] = get() } else { s.problems[w.name.rawValue] = silent }
        }
        if #available(macOS 14, *) {
            // Nothing is there until somebody opens the slider in System Settings. The calls of Accessibility for it don't follow that slider, seen on 27.3.1.
            s.textSize = (value("FontSizeCategory", "com.apple.universalaccess" as CFString) as? [String: Any])?["global"] as? String ?? TextSize.standard.category
        } else {
            s.problems[ConditionName.textSize.rawValue] = "macOS 13 has no such setting"
        }
        return s
    }

    // MARK: Changing

    static func change(_ c: UserSettings) -> UserSettings {
        var out = UserSettings()
        func failed(_ n: ConditionName, _ why: String) { out.problems[n.rawValue] = why }
        func late(_ n: ConditionName) { out.late.insert(n.rawValue) }

        if let l = c.language {
            let ok = write("AppleLanguages", l.languages.isEmpty ? nil : l.languages as CFArray, any)
            if !write("AppleLocale", l.locale.isEmpty ? nil : l.locale as CFString, any) || !ok { failed(.language, "macOS did not write the setting"); failed(.region, "macOS did not write the setting") }
            late(.language); late(.region)
        }
        if let look = c.appearance { appearance(look, failed) }
        if let a = c.accent {
            // Graphite also has gray buttons for the windows.
            _ = write("AppleAquaColorVariant", (a.number == -1 ? 6 : 1) as CFNumber, any)
            if !write("AppleAccentColor", a.number.map { $0 as CFNumber }, any) { failed(.accent, "macOS did not write the setting") }
            // Up to macOS 15 running applications listen to these; people report that macOS 26 does not send them any more.
            for n in ["AppleAquaColorVariantChanged", "AppleColorPreferencesChangedNotification"] { DistributedNotificationCenter.default().postNotificationName(.init(n), object: nil, userInfo: nil, deliverImmediately: true) }
            late(.accent)
        }
        if let wanted = c.corrections {
            // One that was not there before goes away again.
            if !TextCorrections.keys.map({ write($0, wanted[$0].flatMap(TextCorrections.written), any) }).allSatisfy({ $0 }) { failed(.textCorrections, "macOS did not write the setting") }
            // TextEdit of 27.3.1 that was open already went on with what it had.
            late(.textCorrections)
        }
        // What was posted leaves with the loop of the process.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        return out
    }

    private static func appearance(_ look: String, _ failed: (ConditionName, String) -> Void) {
        guard let set = find(skyLight, "SLSSetAppearanceThemeLegacy", Put.self), let automatic = find(skyLight, "SLSSetAppearanceThemeSwitchesAutomatically", Put.self) else {
            return failed(.appearance, "this macOS has no call for it")
        }
        // Without a connection to the window server nothing would come of it.
        _ = find(skyLight, "SLSMainConnectionID", (@convention(c) () -> Int32).self)?()
        automatic(look == "auto")
        if look != "auto" { set(look == "dark") }
    }
}
