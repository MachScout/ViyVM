import Foundation
import ViyCore
import ViyProtocol

/// How to get through the screens that have no other way in: which text tells a screen, and what to do on it.
public struct Recipe: Decodable, Sendable {
    public var screens: [Screen]

    public struct Screen: Decodable, Sendable {
        var name: String
        /// All of these are on it, anywhere inside a line. Case and the kind of apostrophe do not matter.
        var see: [String]?
        /// None of these is.
        var unless: [String]?
        /// Some text is in this part of the screen: left, top, width, height, each 0 to 1. For screens that change their language.
        var textIn: [Double]?
        /// It lies over another screen: buttons are looked for next to the text in `see`, not on all of the screen.
        var dialog: Bool?
        /// It is animated and never stands still, so its steps are repeated until it goes away.
        var moves: Bool?
        /// Empty for a screen that goes away by itself.
        var steps: [Step]
        /// How long it may stay, in seconds.
        var patience: Double?
        private enum CodingKeys: String, CodingKey { case name, see, unless, textIn, dialog, moves, steps = "do", patience }
    }

    /// One of these.
    public struct Step: Decodable, Sendable {
        /// Clicks this text.
        var click: String?
        /// Clicks a place: right of and below the middle of the screen, in pixels.
        var clickAt: [Double]?
        /// Clicks beside a text.
        var beside: Beside?
        var key: String?
        var type: String?
        /// Types the user's `fullName`, `user` or `password`.
        var account: String?
        var wait: Double?
        /// Clears the checkbox at the left of this text, and makes sure that it is clear.
        var uncheck: String?
        struct Beside: Decodable, Sendable { var text: String; var dx, dy: Double }
    }

    public init(json: Data) throws { self = try JSONDecoder().decode(Recipe.self, from: json) }

    /// By the main version of macOS. From 27 on none is needed.
    private static let setups: [Int: [UInt8]] = [13: PackageResources.setup_13_json, 14: PackageResources.setup_14_json, 15: PackageResources.setup_15_json, 26: PackageResources.setup_26_json]

    /// The versions of macOS whose first start ViyVM knows, as `13, 26 and 27`.
    public static func systems(_ locale: Locale = Locale(identifier: "en_GB")) -> String {
        (setups.keys.sorted() + [27]).map { "\($0)" }.formatted(.list(type: .and).locale(locale))
    }

    public static func setup(major: Int) throws -> Recipe {
        guard let json = setups[major] else {
            throw ViyError(.badRequest, "ViyVM can't go through the first start of macOS \(major) by itself yet.", hint: "It can with macOS \(systems()).")
        }
        return try Recipe(json: Data(json))
    }

    static func plain(_ s: String) -> String { s.lowercased().replacing("’", with: "'").trimmingCharacters(in: .whitespaces) }

    private static func has(_ texts: [RecognizedText], _ words: String) -> Bool { let w = plain(words); return texts.contains { plain($0.text).contains(w) } }

    /// The first screen of the recipe that fits. Dialogs stand first in it.
    func screen(_ texts: [RecognizedText], width: Double, height: Double) -> Screen? {
        screens.first { s in
            guard s.see != nil || s.textIn != nil else { return false }
            if let see = s.see, !see.allSatisfy({ Self.has(texts, $0) }) { return false }
            if let no = s.unless, no.contains(where: { Self.has(texts, $0) }) { return false }
            if let a = s.textIn, a.count == 4 {
                return texts.contains { t in let x = t.center.x / width, y = t.center.y / height; return x >= a[0] && x <= a[0] + a[2] && y >= a[1] && y <= a[1] + a[3] }
            }
            return true
        }
    }

    /// The text to click. A dialog repeats the name of a button beneath it, so there the one nearest below its text counts.
    static func target(_ words: String, on s: Screen, _ texts: [RecognizedText]) -> RecognizedText? {
        let w = plain(words), exact = texts.filter { plain($0.text) == w }
        let found = exact.isEmpty ? texts.filter { plain($0.text).contains(w) } : exact
        guard s.dialog == true, let sign = s.see?.first, let anchor = texts.first(where: { plain($0.text).contains(plain(sign)) }) else { return found.last }
        return found.filter { $0.center.y > anchor.center.y }.min { $0.center.y < $1.center.y }
    }
}

/// The screen and the input that a recipe works with.
public protocol RecipeScreen {
    var size: (width: Double, height: Double) { get }
    func texts() throws -> [RecognizedText]
    func perform(_ actions: [InputAction]) throws
    /// Whether the checkbox at the left of the text is on; nil when none is seen there.
    func checkbox(leftOf text: RecognizedText) throws -> (on: Bool, x: Double, y: Double)?
    /// Keeps a picture and gives its path.
    func keepPicture() -> String
}

public struct RecipeRunner {
    public struct Pace: Sendable { var look = 0.4, settle = 1.0, again = 8.0, unknown = 20.0, nudge = 20.0, late = 25.0, blank = 300.0, patience = 60.0, all = 1800.0; public init() {} }

    var recipe: Recipe, account: GuestAccount, pace: Pace, note: (String) -> Void

    public init(recipe: Recipe, account: GuestAccount, pace: Pace = Pace(), note: @escaping (String) -> Void = { _ in }) {
        self.recipe = recipe; self.account = account; self.pace = pace; self.note = note
    }

    /// Goes from screen to screen until `done` says that the end is reached. It never guesses: a screen that it does not know,
    /// or one that does not change after its steps, ends it with a picture.
    public func run(on g: some RecipeScreen, until done: ([RecognizedText]) -> Bool) throws {
        var began = Date()
        var before: [String] = [], beforeScreen: String?, quiet = Date(), shown: String?, since = Date(), acted: [String]?, actedAt = Date(), times = 0, nudged = Date()
        // Since when the screen has something on it that no entry of the recipe fits.
        var strange: Date?
        func stuck(_ why: String, _ texts: [RecognizedText]) -> ViyError {
            ViyError(.timeout, "\(why) The screen is in \(g.keepPicture()). On it: \(texts.map(\.text).joined(separator: " | ").prefix(500))")
        }
        // The greeting of macOS 13 stops after two minutes with nobody there, maybe in a language that is not read here. The mouse wakes it.
        func nudge() {
            guard Date().timeIntervalSince(max(quiet, nudged)) > pace.nudge else { return }
            nudged = Date()
            for x in [0.3, 0.32] { try? g.perform([.move(x: (g.size.width * x).rounded(), y: (g.size.height * 0.1).rounded())]) }
        }
        while true {
            Thread.sleep(forTimeInterval: pace.look)
            let asked = Date(), read = try? g.texts(), took = Date().timeIntervalSince(asked)
            // While this Mac could not read the screen, the machine was not slow.
            if took > pace.late { began += took; since += took; quiet += took; strange? += took }
            guard let texts = read else {
                nudge()
                if Date().timeIntervalSince(quiet) > pace.blank { throw stuck("The machine shows nothing.", []) }
                continue
            }
            if done(texts) { return }
            if Date().timeIntervalSince(began) > pace.all { throw stuck("The first start takes too long.", texts) }
            let words = texts.map(\.text)
            guard let s = recipe.screen(texts, width: g.size.width, height: g.size.height) else {
                beforeScreen = nil; shown = nil
                if texts.isEmpty {
                    strange = nil; nudge()
                    if Date().timeIntervalSince(quiet) > pace.blank { throw stuck("The machine shows nothing.", texts) }
                } else {
                    // Counted from when something shows, not from the black screen before it: a long start must not use it up.
                    let first = strange ?? Date()
                    strange = first
                    if Date().timeIntervalSince(first) > pace.unknown { throw stuck("This screen is not known.", texts) }
                }
                continue
            }
            quiet = Date(); strange = nil
            if shown != s.name { note(s.name); shown = s.name; since = Date(); times = 0; acted = nil }
            if Date().timeIntervalSince(since) > (s.patience ?? pace.patience) { throw stuck("The screen \"\(s.name)\" does not go away.", texts) }
            // Screens slide in; only one that stands still gets clicks.
            guard s.moves == true || beforeScreen == s.name && before == words else { beforeScreen = s.name; before = words; continue }
            if s.steps.isEmpty { continue }
            // A click may get lost, but a slow machine may also just not have drawn the next screen yet: then a second click
            // would land on that one.
            if s.moves != true, acted == words, Date().timeIntervalSince(actedAt) < pace.again { continue }
            if acted == words { times += 1 } else { times = 1 }
            guard times <= 3 else { throw stuck("The screen \"\(s.name)\" does not change.", texts) }
            acted = words
            for step in s.steps { try perform(step, s, texts, g) }
            beforeScreen = nil; actedAt = Date()
            Thread.sleep(forTimeInterval: pace.settle)
        }
    }

    private func perform(_ step: Recipe.Step, _ s: Recipe.Screen, _ texts: [RecognizedText], _ g: some RecipeScreen) throws {
        func find(_ words: String) throws -> RecognizedText {
            // An earlier step may have changed the screen.
            if let t = try Recipe.target(words, on: s, texts) ?? Recipe.target(words, on: s, g.texts()) { return t }
            throw ViyError(.timeout, "On the screen \"\(s.name)\" there is no \"\(words)\". The screen is in \(g.keepPicture())")
        }
        if let w = step.click { let t = try find(w); try g.perform([.click(x: t.center.x, y: t.center.y)]) }
        if let p = step.clickAt, p.count == 2 { try g.perform([.click(x: g.size.width / 2 + p[0], y: g.size.height / 2 + p[1])]) }
        if let b = step.beside { let t = try find(b.text); try g.perform([.click(x: t.center.x + b.dx, y: t.center.y + b.dy)]) }
        if let k = step.key { try g.perform([.key(k)]) }
        if let t = step.type { try g.perform([.type(t)]) }
        if let a = step.account {
            switch a {
            case "user": try g.perform([.type(account.user)])
            case "fullName": try g.perform([.type(account.fullName)])
            case "password": try g.perform([.type(account.password.reveal())])
            default: throw ViyError(.internalError, "The recipe asks for \"\(a)\" of the account.")
            }
        }
        if let w = step.wait { Thread.sleep(forTimeInterval: w) }
        if let u = step.uncheck {
            let t = try find(u)
            guard let box = try g.checkbox(leftOf: t) else { throw ViyError(.timeout, "There is no checkbox at \"\(u)\". The screen is in \(g.keepPicture())") }
            if box.on {
                try g.perform([.click(x: box.x, y: box.y)]); Thread.sleep(forTimeInterval: pace.settle)
                let after = try g.checkbox(leftOf: t)
                guard after?.on == false else { throw ViyError(.timeout, "\"\(u)\" can't be switched off. The screen is in \(g.keepPicture())") }
            }
        }
    }
}

/// The user of a new machine.
public struct GuestAccount: Sendable {
    public var user: String, password: Secret, fullName: String
    public init(user: String, password: Secret, fullName: String? = nil) { self.user = user; self.password = password; self.fullName = fullName ?? user }

    /// From JSON: {"user": "…", "password": "…", "fullName": "…"}
    public init(file: URL) throws {
        struct File: Decodable { var user, password: String; var fullName: String? }
        guard let f = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(File.self, from: $0) }), !f.user.isEmpty, !f.password.isEmpty else {
            throw ViyError(.badRequest, "Can't read the account from \(file.path).", hint: #"It has to be JSON: {"user": "…", "password": "…", "fullName": "…"}"#)
        }
        self.init(user: f.user, password: Secret(f.password), fullName: f.fullName)
        try check()
    }

    /// A password that is typed the same with every keyboard of macOS that has Latin letters in their places.
    public static func made(user: String = "viy") -> GuestAccount {
        GuestAccount(user: user, password: Secret(String((0..<20).map { _ in "abcdefghjkmnprstuvwx23456789".randomElement()! })), fullName: "ViyVM")
    }

    func check() throws {
        guard user.range(of: "^[a-z_][a-z0-9_-]{0,30}$", options: .regularExpression) != nil else {
            throw ViyError(.badRequest, "Bad user name for macOS.", hint: "Small Latin letters, digits, - and _.")
        }
        guard password.reveal().allSatisfy({ $0.isASCII && !$0.isNewline }), fullName.allSatisfy({ $0.isASCII && !$0.isNewline }) else {
            throw ViyError(.badRequest, "The password and the full name must be typed on a US keyboard, so only ASCII works.")
        }
    }
}
