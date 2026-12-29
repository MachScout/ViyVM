import Foundation

extension Capability {
    public static let conditions = Capability(rawValue: "conditions.v1")
    /// They know `textCorrections` too.
    public static let textCorrections = Capability(rawValue: "conditions.corrections.v1")
}

/// What an application finds around it. The names are those of the fields in `ConditionChange` and `ConditionState`.
public enum ConditionName: String, Codable, Sendable, CaseIterable {
    case language, region, timeZone, time, freeSpace, appearance, accent, textCorrections, moreContrast, lessMotion, lessTransparency, textSize

    public var words: String {
        switch self {
        case .timeZone: "time zone"
        case .freeSpace: "free space"
        case .textCorrections: "text corrections"
        case .moreContrast: "more contrast"
        case .lessMotion: "less motion"
        case .lessTransparency: "less transparency"
        case .textSize: "text size"
        default: rawValue
        }
    }

    /// They are in a file of the user that macOS opens only to System Settings and to programs with Full Disk Access: from 13.6 to 27.3.1 a write by
    /// anybody else came to nothing. The guest tools don't get that right, so the runner goes through System Settings for these.
    public static let inSettings: Set<ConditionName> = [.moreContrast, .lessMotion, .lessTransparency, .textSize]
}

public enum Appearance: String, Codable, Sendable, CaseIterable {
    case light, dark
    /// By the time of the day.
    case auto
}

public enum AccentColor: String, Codable, Sendable, CaseIterable {
    case multicolor, graphite, red, orange, yellow, green, blue, purple, pink
    /// `AppleAccentColor`; nil when macOS has no such key, which means multicolor.
    public var number: Int? { switch self { case .multicolor: nil; case .graphite: -1; case .red: 0; case .orange: 1; case .yellow: 2; case .green: 3; case .blue: 4; case .purple: 5; case .pink: 6 } }
    public init?(number: Int?) { guard let c = Self.allCases.first(where: { $0.number == number }) else { return nil }; self = c }
}

public enum TextSize: String, Codable, Sendable, CaseIterable {
    case small, standard, large, huge
    /// As macOS keeps it.
    public var category: String { switch self { case .small: "S"; case .standard: "DEFAULT"; case .large: "XXL"; case .huge: "AX3" } }
    public init?(category: String) { guard let s = Self.allCases.first(where: { $0.category == category }) else { return nil }; self = s }

    /// All that the slider in System Settings has, in this order.
    private static let all = ["XXXS", "XXS", "XS", "S", "DEFAULT", "M", "L", "XL", "XXL", "XXXL", "AX1", "AX2", "AX3", "AX4", "AX5"]
    /// Where the slider is for one of the words above, or for a size of macOS that has no word here.
    public static func place(_ word: String) -> Int? { all.firstIndex(of: TextSize(rawValue: word)?.category ?? word) }
}

/// A number of bytes; also read from texts such as `500MB`, `1.5 GB`.
public struct ByteSize: Codable, Hashable, Sendable {
    public var bytes: Int64
    public init(_ bytes: Int64) { self.bytes = bytes }

    public init(parsing text: String) throws {
        guard let m = text.trimmingCharacters(in: .whitespaces).uppercased().wholeMatch(of: /([0-9]{1,12}(?:\.[0-9]{1,3})?) ?(B|KB|MB|GB|TB)?/), let n = Double(m.1), m.2 != nil || n >= 1_000_000 else {
            throw ViyError(.badRequest, "\"\(text)\" is not a size.", hint: "Write it like 500MB or 1.5GB.")
        }
        let unit: Double = switch m.2 { case "KB"?: 1e3; case "MB"?: 1e6; case "GB"?: 1e9; case "TB"?: 1e12; default: 1 }
        bytes = Int64(min(n * unit, 1e15))
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Int64.self) { self.init(n) } else {
            let text = try c.decode(String.self)
            do { self = try ByteSize(parsing: text) } catch let e as ViyError { throw DecodingError.dataCorruptedError(in: c, debugDescription: "\(e.message) \(e.hint ?? "")") }
        }
    }
    public func encode(to encoder: any Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(bytes) }

    /// `500 MB`, `63.9 GB`: as Finder counts, with 1000.
    public var text: String {
        let (n, unit) = bytes >= 1_000_000_000 ? (Double(bytes) / 1e9, "GB") : (Double(bytes) / 1e6, "MB"), r = (n * 10).rounded() / 10
        return (r == r.rounded() ? "\(Int64(r))" : "\(r)") + " " + unit
    }
}

/// `conditions.set` and `vm.conditions_set`: what is not named stays as it is.
public struct ConditionChange: Codable, Hashable, Sendable {
    /// Everything that is not named here goes back to what it was before the first change.
    public var reset: Bool?
    /// Such as `uk`, `pt-BR`, `zh-Hans`.
    public var language: String?
    /// Such as `UA`.
    public var region: String?
    /// Such as `Europe/Kyiv`.
    public var timeZone: String?
    /// See `ClockText`.
    public var time: String?
    /// How much is left on the disk.
    public var freeSpace: ByteSize?
    public var appearance: Appearance?
    public var accent: AccentColor?
    /// Whether macOS corrects what is typed: capital letters, spelling, a period for two spaces, typographic quotes and dashes, and words that it proposes.
    public var textCorrections: Bool?
    public var moreContrast, lessMotion, lessTransparency: Bool?
    public var textSize: TextSize?
    /// Restarts macOS when parts of it still have another language or region.
    public var restart: Bool?

    public init(reset: Bool? = nil, language: String? = nil, region: String? = nil, timeZone: String? = nil, time: String? = nil, freeSpace: ByteSize? = nil, appearance: Appearance? = nil,
                accent: AccentColor? = nil, textCorrections: Bool? = nil, moreContrast: Bool? = nil, lessMotion: Bool? = nil, lessTransparency: Bool? = nil, textSize: TextSize? = nil, restart: Bool? = nil) {
        self.reset = reset; self.language = language; self.region = region; self.timeZone = timeZone; self.time = time; self.freeSpace = freeSpace; self.appearance = appearance
        self.accent = accent; self.textCorrections = textCorrections; self.moreContrast = moreContrast; self.lessMotion = lessMotion; self.lessTransparency = lessTransparency; self.textSize = textSize; self.restart = restart
    }

    /// Seconds a client has to wait for the answer.
    public var patience: Double { restart == true ? 420 : reset == true || moreContrast != nil || lessMotion != nil || lessTransparency != nil || textSize != nil ? 240 : 120 }
    /// The guest tools, macOS itself and its swap need some of the disk. Below this APFS may refuse even to delete.
    public static let leastSpace = ByteSize(100_000_000)

    /// Finds what is wrong with it before anything is changed.
    public func check() throws {
        func bad(_ why: String, _ hint: String) -> ViyError { ViyError(.badRequest, why, hint: hint) }
        if let language, LanguageTag(language) == nil { throw bad("\"\(language)\" is not a language.", "Write it like uk, pt-BR or zh-Hans.") }
        if let region, LanguageTag.region(region) == nil { throw bad("\"\(region)\" is not a region.", "Write two letters, like UA.") }
        if let timeZone, timeZone.wholeMatch(of: /[A-Za-z0-9_+\-]+(\/[A-Za-z0-9_+\-]+)*/) == nil { throw bad("\"\(timeZone)\" is not a time zone.", "Write it like Europe/Kyiv or GMT.") }
        if let time { _ = try ClockText(time) }
        if let freeSpace, freeSpace.bytes < Self.leastSpace.bytes { throw bad("\(freeSpace.text) is too little: macOS and the guest tools need \(Self.leastSpace.text).", "For a disk that is full to the last byte give the application a small disk image of its own.") }
    }

    /// The same for the same change, in whatever order it was put together.
    public var summary: String {
        let all: [(ConditionName, String?)] = [
            (.language, language), (.region, region), (.timeZone, timeZone), (.time, time), (.freeSpace, freeSpace.map { "\($0.bytes)" }), (.appearance, appearance?.rawValue), (.accent, accent?.rawValue), (.textCorrections, textCorrections.map { "\($0)" }),
            (.moreContrast, moreContrast.map { "\($0)" }), (.lessMotion, lessMotion.map { "\($0)" }), (.lessTransparency, lessTransparency.map { "\($0)" }), (.textSize, textSize?.rawValue)]
        return ((reset == true ? ["reset"] : []) + all.compactMap { n, v in v.map { "\(n.rawValue)=\($0)" } } + (restart == true ? ["restart"] : [])).joined(separator: " ")
    }

    /// Both together; where they differ the other one counts.
    public func merging(_ o: ConditionChange) -> ConditionChange {
        ConditionChange(reset: o.reset ?? reset, language: o.language ?? language, region: o.region ?? region, timeZone: o.timeZone ?? timeZone, time: o.time ?? time, freeSpace: o.freeSpace ?? freeSpace,
                        appearance: o.appearance ?? appearance, accent: o.accent ?? accent, textCorrections: o.textCorrections ?? textCorrections, moreContrast: o.moreContrast ?? moreContrast, lessMotion: o.lessMotion ?? lessMotion,
                        lessTransparency: o.lessTransparency ?? lessTransparency, textSize: o.textSize ?? textSize, restart: o.restart ?? restart)
    }
}

/// `uk`, `pt-BR`, `zh-Hans`, `zh-Hant-TW`.
public struct LanguageTag: Equatable, Sendable {
    public var language: String, script, region: String?

    public init?(_ text: String) {
        guard let m = text.replacingOccurrences(of: "_", with: "-").wholeMatch(of: /([A-Za-z]{2,3})(?:-([A-Za-z]{4}))?(?:-([A-Za-z]{2}|[0-9]{3}))?/) else { return nil }
        language = m.1.lowercased(); script = m.2.map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }; region = m.3.map { $0.uppercased() }
    }
    public static func region(_ text: String) -> String? { text.wholeMatch(of: /[A-Za-z]{2}|[0-9]{3}/) == nil ? nil : text.uppercased() }

    var words: String { ([language, script].compactMap { $0 }).joined(separator: "-") }

    /// Arguments for the start of one application, which needs nothing else to be changed.
    public static func arguments(language: String?, region: String?) throws -> [String] {
        try ConditionChange(language: language, region: region).check()
        var out: [String] = []
        let tag = language.flatMap(LanguageTag.init), region = region.flatMap(Self.region) ?? tag?.region
        if let tag { out += ["-AppleLanguages", "(\"\(([tag.words, tag.region].compactMap { $0 }).joined(separator: "-"))\")"] }
        if let region { out += ["-AppleLocale", "\(tag?.words ?? "en")_\(region)"] } else if let tag { out += ["-AppleLocale", tag.words] }
        return out
    }
}

/// `AppleLanguages` and `AppleLocale` of a user. Empty ones are not set at all.
public struct UserLanguage: Codable, Hashable, Sendable {
    public var languages: [String], locale: String
    public init(languages: [String], locale: String) { self.languages = languages; self.locale = locale }

    public var language: String? { languages.first }
    /// Of `uk_UA` and of `en_US@rg=uazzzz`, which macOS writes when the region is not one of the language.
    public var region: String? {
        if let m = locale.firstMatch(of: /[@;]rg=([A-Za-z]{2}|[0-9]{3})/) { return m.1.uppercased() }
        return locale.prefix { $0 != "@" }.split(separator: "_").dropFirst().last.flatMap { LanguageTag.region(String($0)) }
    }

    /// As System Settings would leave it: the language goes to the front of the list, the region stays unless one is named.
    public func with(language: String?, region: String?) -> UserLanguage {
        var out = self
        let named = region.flatMap(LanguageTag.region)
        if let tag = language.flatMap(LanguageTag.init) {
            let place = named ?? tag.region ?? self.region
            // A region that belongs to the language, as in pt-BR, is a part of its name.
            let name = [tag.words, tag.region ?? place].compactMap { $0 }.joined(separator: "-")
            out.languages = [name] + languages.filter { LanguageTag($0).map { $0.language != tag.language || $0.script != tag.script } ?? true }
            out.locale = [tag.words, place].compactMap { $0 }.joined(separator: "_")
        } else if let named {
            let own = locale.prefix { $0 != "_" && $0 != "@" }
            out.locale = "\(own.isEmpty ? Substring(languages.first.flatMap(LanguageTag.init)?.words ?? "en") : own)_\(named)"
        }
        return out
    }
}

/// A moment for the clock of the VM: `2027-03-28 01:59:50` there, `2027-03-28T00:59:50Z` or with `+02:00` anywhere, or from the right time on: `+30d`, `-2h`.
public struct ClockText: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Seconds from the right time.
        case ahead(Double)
        case moment(Double)
        case local(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int)
    }
    public let kind: Kind, text: String
    /// What the clock of a Mac takes without trouble: the years 2000 to 2099.
    static let known = 946_684_800.0..<4_102_444_800

    public init(_ text: String) throws {
        self.text = text
        let t = text.trimmingCharacters(in: .whitespaces)
        if let m = t.wholeMatch(of: /([+\-])([0-9]{1,9})([smhd])/) {
            let unit: Double = switch m.3 { case "s": 1; case "m": 60; case "h": 3600; default: 86_400 }
            kind = .ahead((m.1 == "-" ? -1 : 1) * Double(m.2)! * unit)
            return
        }
        guard let m = t.wholeMatch(of: /([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[T ]([0-9]{2}):([0-9]{2})(?::([0-9]{2}))?(Z|[+\-][0-9]{2}:?[0-9]{2})?)?/) else {
            throw ViyError(.badRequest, "\"\(text)\" is not a time.", hint: "Write it like \"2027-03-28 01:59:50\" in the time zone of the VM, 2027-03-28T00:59:50Z, or from now on: +30d, -2h.")
        }
        let local = Kind.local(year: Int(m.1)!, month: Int(m.2)!, day: Int(m.3)!, hour: m.4.map { Int($0)! } ?? 0, minute: m.5.map { Int($0)! } ?? 0, second: m.6.flatMap { $0 }.map { Int($0)! } ?? 0)
        if let zone = m.7 {
            let digits = zone.filter(\.isNumber), seconds = zone == "Z" ? 0 : (Int(digits.prefix(2))! * 3600 + Int(digits.suffix(2))! * 60) * (zone.hasPrefix("-") ? -1 : 1)
            guard let there = TimeZone(secondsFromGMT: seconds) else { throw ViyError(.badRequest, "\"\(text)\" has no such time zone.") }
            kind = .moment(try Self.seconds(local, there, text))
        } else {
            // Nonsense such as a month 13 is found now, a missing hour when the time zone is known.
            _ = try Self.seconds(local, TimeZone(secondsFromGMT: 0)!, text)
            kind = local
        }
    }

    /// Seconds since 1970. A time that comes twice, when the summer ends, is the first one.
    public func seconds(in zone: TimeZone, now: Double) throws -> Double {
        let s = switch kind { case .ahead(let d): now + d; case .moment(let m): m; case .local: try Self.seconds(kind, zone, text) }
        guard Self.known.contains(s) else { throw ViyError(.badRequest, "The clock can be set to the years 2000 to 2099, not to \"\(text)\".") }
        return s
    }

    private static func seconds(_ k: Kind, _ zone: TimeZone, _ text: String) throws -> Double {
        guard case .local(let year, let month, let day, let hour, let minute, let second) = k else { return 0 }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let parts = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let d = c.date(from: parts), c.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d) == parts else {
            throw ViyError(.badRequest, "The time \"\(text)\" does not exist\(zone.secondsFromGMT(for: Date(timeIntervalSince1970: 0)) == 0 && zone.nextDaylightSavingTimeTransition == nil ? "" : " in \(zone.identifier)").", hint: "When the summer time begins an hour is left out.")
        }
        return d.timeIntervalSince1970
    }

    /// `2027-03-28 01:59:50`.
    public static func local(_ seconds: Double, in zone: TimeZone) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let p = c.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date(timeIntervalSince1970: seconds))
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d", p.year!, p.month!, p.day!, p.hour!, p.minute!, p.second!)
    }
}

/// `conditions.get`, `conditions.clock` and, with a change, `conditions.set`. The guest can't know the right time by itself.
public struct ConditionRequest: Codable, Sendable {
    /// Seconds since 1970, by the clock of the Mac that runs the VM.
    public var now: Double
    public var change: ConditionChange?
    public init(now: Double, change: ConditionChange? = nil) { self.now = now; self.change = change }
}

/// How it is in the VM, read from the system there.
public struct ConditionState: Codable, Equatable, Sendable {
    public var language, region, timeZone: String?
    /// In the time zone of the VM.
    public var time: String?
    /// Seconds from the right time; behind it when negative. Nil when it is right.
    public var ahead: Double?
    /// Whether macOS there sets its clock by the network.
    public var networkTime: Bool?
    public var freeSpace, diskSize: ByteSize?
    /// Reserved to make the free space small.
    public var heldSpace: ByteSize?
    public var appearance: String?, accent: String?
    /// `on`, `off`, or `partly` when only some of them are switched off.
    public var textCorrections: String?
    public var moreContrast, lessMotion, lessTransparency: Bool?
    public var textSize: String?
    /// Those that a reset takes back.
    public var changed: [ConditionName] = []
    /// Finder, the menu bar and other parts of macOS that run still have another language or region.
    public var restartPending: Bool?
    /// What could not be read, and why.
    public var unknown: [String: String] = [:]
    public init() {}
}

/// What became of one condition.
public struct ConditionStep: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable { case set, already, back, failed }
    /// Who notices.
    public enum Effect: String, Codable, Sendable {
        case running
        /// Applications that start from now on; those that run may keep what they had.
        case newApps = "new_apps"
    }
    public var name: ConditionName
    public var outcome: Outcome
    public var value: String?
    public var effect: Effect?
    public var problem: String?
    public init(_ name: ConditionName, _ outcome: Outcome, value: String? = nil, effect: Effect? = nil, problem: String? = nil) {
        self.name = name; self.outcome = outcome; self.value = value; self.effect = effect; self.problem = problem
    }

    public var line: String {
        let head = "\(name.words): "
        switch outcome {
        case .failed: return head + "FAILED, \(problem ?? "no reason was given")"
        case .already: return head + "\(value ?? "") already"
        case .set, .back:
            let who = switch effect { case .newApps?: "; for applications that start from now on, those that run may keep the old one"; case .running?, nil: "" }
            return head + (outcome == .back ? "back to " : "") + (value ?? "") + who
        }
    }
}

/// Answer of `conditions.set` and `vm.conditions_set`; without steps that of `vm.conditions`.
public struct ConditionResult: Codable, Equatable, Sendable {
    public var steps: [ConditionStep]
    public var state: ConditionState
    public var restarted: Bool?
    public init(steps: [ConditionStep] = [], state: ConditionState, restarted: Bool? = nil) { self.steps = steps; self.state = state; self.restarted = restarted }
    public var failed: [ConditionStep] { steps.filter { $0.outcome == .failed } }

    public var lines: [String] {
        guard steps.isEmpty else {
            return steps.map(\.line) + (restarted == true ? ["macOS in the VM was restarted"] : [])
                + (state.restartPending == true ? ["Finder, the menu bar and other parts of macOS that run keep the old language and region until a restart; it can be asked for with the change (restart)"] : [])
        }
        return state.lines
    }
}

extension ConditionState {
    public var lines: [String] {
        func line(_ n: ConditionName, _ value: String?) -> String? {
            guard let text = value ?? unknown[n.rawValue].map({ "unknown: \($0)" }) else { return nil }
            return n.words.padding(toLength: 18, withPad: " ", startingAt: 0) + " " + text + (changed.contains(n) ? "  (changed)" : "")
        }
        func onOff(_ b: Bool?) -> String? { b.map { $0 ? "on" : "off" } }
        var clock = time.map { $0 + (ahead.map { ", \(Self.span($0))" } ?? ", right") }
        if let c = clock, let networkTime { clock = c + (networkTime ? ", set by the network" : ", not set by the network") }
        let space = freeSpace.map { f in f.text + (diskSize.map { " of \($0.text)" } ?? "") + (heldSpace.map { ", \($0.text) held" } ?? "") }
        let all = [line(.language, language), line(.region, region), line(.timeZone, timeZone), line(.time, clock), line(.freeSpace, space), line(.appearance, appearance), line(.accent, accent), line(.textCorrections, textCorrections),
                   line(.moreContrast, onOff(moreContrast)), line(.lessMotion, onOff(lessMotion)), line(.lessTransparency, onOff(lessTransparency)), line(.textSize, textSize)]
        return all.compactMap { $0 } + (restartPending == true ? ["Finder, the menu bar and other parts of macOS keep an older language or region until a restart"] : [])
    }

    /// `92 d 3 h ahead`.
    static func span(_ seconds: Double) -> String {
        var left = Int(abs(seconds).rounded()), out: [String] = []
        for (unit, size) in [("d", 86_400), ("h", 3600), ("min", 60), ("s", 1)] { if left >= size { out.append("\(left / size) \(unit)"); left %= size } }
        return out.prefix(2).joined(separator: " ") + (seconds < 0 ? " behind" : " ahead")
    }
}
