import CoreGraphics
import Foundation
import Testing
@testable import ViyImageBuilder
import ViyCore
import ViyProtocol

private func t(_ text: String, _ x: Double, _ y: Double, _ w: Double = 60) -> RecognizedText { RecognizedText(text: text, frame: Rect(x: x - w / 2, y: y - 7, width: w, height: 14)) }

/// Screens that follow each other when the right thing is clicked.
private final class FakeScreen: RecipeScreen, @unchecked Sendable {
    struct Page { var texts: [RecognizedText]; var next: (InputAction) -> Bool; var box: Bool? }
    var pages: [Page], done: [InputAction] = [], pictures = 0
    init(_ pages: [Page]) { self.pages = pages }
    let size = (width: 1280.0, height: 800.0)
    func texts() -> [RecognizedText] { pages.first?.texts ?? [] }
    func perform(_ actions: [InputAction]) {
        for a in actions {
            done.append(a)
            if let box = pages.first?.box, case .click(let x, _, _, _, _) = a, x == 7 { pages[0].box = !box; continue }
            if pages.first?.next(a) == true { pages.removeFirst() }
        }
    }
    func checkbox(leftOf text: RecognizedText) -> (on: Bool, x: Double, y: Double)? { pages.first?.box.map { ($0, 7, text.center.y) } }
    func keepPicture() -> String { pictures += 1; return "/picture.png" }
}

private func clicked(_ x: Double, _ y: Double) -> (InputAction) -> Bool {
    { if case .click(let a, let b, _, _, _) = $0 { abs(a - x) < 1 && abs(b - y) < 1 } else { false } }
}

private let account = GuestAccount(user: "tester", password: Secret("pass-word-1"), fullName: "Test User")
private let quick: RecipeRunner.Pace = { var p = RecipeRunner.Pace(); p.look = 0.002; p.settle = 0.002; p.again = 0.05; p.unknown = 0.15; p.nudge = 0.05; p.blank = 0.4; p.patience = 0.5; p.all = 5; return p }()

private func run(_ json: String, _ s: FakeScreen) throws {
    try RecipeRunner(recipe: Recipe(json: Data(json.utf8)), account: account, pace: quick).run(on: s) { $0.contains { $0.text == "Finder" } }
}
private func problem(_ body: () throws -> Void) -> String? { do { try body(); return nil } catch { return (error as? ViyError)?.message } }

@Suite struct RecipeTests {
    private let desktop = FakeScreen.Page(texts: [t("Finder", 70, 12)], next: { _ in false })

    @Test func aDialogGetsItsOwnButton() throws {
        // The sheet beneath has an Agree too, lower on the screen.
        let texts = [t("Terms and Conditions", 640, 290), t("I have read and agree to the license", 640, 380), t("Agree", 700, 450), t("Agree", 980, 670)]
        let s = FakeScreen([.init(texts: texts, next: clicked(700, 450)), desktop])
        try run(#"{"screens": [{"name": "sure", "dialog": true, "see": ["I have read and agree"], "do": [{"click": "Agree"}]}, {"name": "license", "see": ["Terms and Conditions"], "do": [{"click": "Agree"}]}]}"#, s)
        #expect(s.done.count == 1)
    }

    @Test func aScreenThatDoesNotChangeEndsIt() throws {
        let s = FakeScreen([.init(texts: [t("Data & Privacy", 640, 290), t("Continue", 980, 670)], next: { _ in false })])
        let why = problem { try run(#"{"screens": [{"name": "privacy", "see": ["Data & Privacy"], "do": [{"click": "Continue"}]}]}"#, s) }
        #expect(why?.contains("does not change") == true && s.done.count <= 3 && s.pictures == 1, "\(why ?? "-")")
    }

    @Test func aSlowScreenIsNotClickedTwice() throws {
        // The next screen comes only after a while, and has a button in the same place.
        final class Slow: RecipeScreen {
            var clicks: [Date] = [], began = Date()
            let size = (width: 1280.0, height: 800.0)
            func texts() -> [RecognizedText] { clicks.first.map { Date().timeIntervalSince($0) > 0.03 } == true ? [t("Finder", 70, 12)] : [t("Language", 640, 290), t("Continue", 980, 670)] }
            func perform(_ actions: [InputAction]) { clicks.append(Date()) }
            func checkbox(leftOf text: RecognizedText) -> (on: Bool, x: Double, y: Double)? { nil }
            func keepPicture() -> String { "" }
        }
        let s = Slow()
        try RecipeRunner(recipe: Recipe(json: Data(#"{"screens": [{"name": "l", "see": ["Language"], "do": [{"click": "Continue"}]}]}"#.utf8)), account: account, pace: quick).run(on: s) { $0.contains { $0.text == "Finder" } }
        #expect(s.clicks.count == 1)
    }

    @Test func aScreenWithoutTextIsWokenWithTheMouse() throws {
        let s = FakeScreen([.init(texts: [], next: { if case .move = $0 { true } else { false } }), desktop])
        try run(#"{"screens": [{"name": "x", "see": ["Something"], "do": []}]}"#, s)
        #expect(!s.done.isEmpty && s.done.allSatisfy { if case .move = $0 { true } else { false } })
    }

    @Test func anUnknownScreenEndsItAndAnEmptyOneGetsMoreTime() throws {
        let recipe = #"{"screens": [{"name": "x", "see": ["Something"], "do": []}]}"#
        let why = problem { try run(recipe, FakeScreen([.init(texts: [t("New in macOS", 640, 300)], next: { _ in false })])) }
        #expect(why?.contains("not known") == true && why?.contains("New in macOS") == true)
        let began = Date()
        #expect(problem { try run(recipe, FakeScreen([.init(texts: [], next: { _ in false })])) }?.contains("shows nothing") == true)
        #expect(Date().timeIntervalSince(began) >= 0.4)
    }

    @Test func aLongStartDoesNotUseUpTheTimeForAnUnknownScreen() throws {
        // Black for longer than an unknown screen may stay, then an animation that reads as nonsense, then its button.
        final class Starting: RecipeScreen {
            let began = Date(), size = (width: 1280.0, height: 800.0)
            var clicked = false
            func texts() -> [RecognizedText] {
                let t0 = Date().timeIntervalSince(began)
                if clicked { return [t("Finder", 70, 12)] }
                return t0 < 0.25 ? [] : t0 < 0.3 ? [t("ní", 640, 390)] : [t("Continue", 640, 682)]
            }
            func perform(_ actions: [InputAction]) { if actions.contains(where: { if case .click = $0 { true } else { false } }) { clicked = true } }
            func checkbox(leftOf text: RecognizedText) -> (on: Bool, x: Double, y: Double)? { nil }
            func keepPicture() -> String { "" }
        }
        let recipe = #"{"screens": [{"name": "hello", "moves": true, "textIn": [0.4, 0.82, 0.2, 0.06], "do": [{"clickAt": [0, 282]}]}]}"#
        try RecipeRunner(recipe: Recipe(json: Data(recipe.utf8)), account: account, pace: quick).run(on: Starting()) { $0.contains { $0.text == "Finder" } }
    }

    @Test func aCheckboxIsClearedAndLookedAtAgain() throws {
        let recipe = #"{"screens": [{"name": "analytics", "see": ["Analytics"], "do": [{"uncheck": "Share Mac Analytics"}, {"click": "Continue"}]}]}"#
        let texts = [t("Analytics", 640, 290), t("Share Mac Analytics", 600, 400), t("Continue", 980, 670)]
        let on = FakeScreen([.init(texts: texts, next: clicked(980, 670), box: true), desktop]); try run(recipe, on)
        #expect(on.done.count == 2)
        let off = FakeScreen([.init(texts: texts, next: clicked(980, 670), box: false), desktop]); try run(recipe, off)
        #expect(off.done.count == 1)
    }

    @Test func thePasswordIsTypedAndNeverTold() throws {
        let s = FakeScreen([.init(texts: [t("Create", 640, 290)], next: { _ in false })])
        let why = problem { try run(#"{"screens": [{"name": "user", "see": ["Create"], "do": [{"account": "user"}, {"key": "tab"}, {"account": "password"}]}]}"#, s) }
        #expect(s.done.prefix(3) == [.secret("tester", field: "user"), .key("tab"), .secret("pass-word-1", field: "password")])
        #expect(why?.contains("pass-word-1") == false && !"\(account)".contains("pass-word-1"))
    }

    /// Text of real screens of macOS 13.6 at 1280×800; the first is one where the button at the left was not recognized. 14.6.1
    /// has the same screens.
    @Test(arguments: [13, 14], [
        ("Apple ID", ["Sign In with Your Apple ID", "Email", "Apple ID", "Back", "Continue"]),
        ("no Apple ID, sure", ["Sign In with Your Apple ID", "Are you sure you want to skip", "signing in with an Apple ID?", "Don't Skip", "Skip"]),
        ("no location, sure", ["Location Se", "Are you sure you don’t want to", "use Location Services?", "Don’t Use", "Use Location Services", "Continue", "Back"]),
        ("language", ["Sprache", "Deutsch", "Français", "English", "English (UK)", "English (Australia)"]),
        ("accessibility", ["Accessibility", "Vision", "Motor", "Hearing", "Cognitive", "Not Now"]),
        ("creating the user", ["Create a Computer Account", "Creating account…", "Continue"]),
        ("user", ["Create a Computer Account", "Full name:", "Account name:", "Password:", "Continue"]),
        ("analytics", ["Analytics", "Share Mac Analytics with Apple", "Continue"]),
        ("hello", ["#%&"]),
    ]) func recipesOf13And14KnowTheirScreens(_ major: Int, _ screen: (name: String, words: [String])) throws {
        try knows(major, screen.name, screen.words)
    }

    private func knows(_ major: Int, _ name: String, _ words: [String], _ place: SourceLocation = #_sourceLocation) throws {
        // The greeting is known by where its button is, not by its words.
        let texts = words.enumerated().map { t($1, 640, name == "hello" ? (major == 26 ? 682 : 722) : 200 + Double($0) * 25) }
        #expect(try Recipe.setup(major: major).screen(texts, width: 1280, height: 800)?.name == name, sourceLocation: place)
    }

    /// Text of real screens of macOS 15.6.1 at 1280×800. The button "Set Up Later" at the left is not recognized there either.
    private static let screensOf15: [(String, [String])] = [
        ("hello", ["#%&"]),
        ("language", ["Language", "English", "English (UK)", "English (Australia)"]),
        ("country", ["Select Your Country or Region", "United States", "Continue"]),
        ("migration", ["Transfer Your Data to This Mac", "From a Windows PC", "Set up as new", "Continue", "Back"]),
        ("keyboard and languages", ["Written and Spoken Languages", "Preferred Languages", "Dictation", "Continue"]),
        ("accessibility", ["Accessibility", "Hearing", "Vision", "Cognitive", "Motor", "Not Now", "Back"]),
        ("data and privacy", ["Data & Privacy", "Continue"]),
        ("user", ["Create a Mac Account", "Full name:", "Account name:", "Password:", "Hint:", "Continue", "Back"]),
        ("creating the user", ["Create a Mac Account", "Creating account…", "Continue"]),
        ("Apple Account", ["Sign In to Your Apple Account", "Email or Phone Number", "Forgot password?", "Continue", "Back"]),
        ("no Apple Account, sure", ["Sign In to Your Apple Account", "Are you sure you want to skip", "signing in with an Apple", "Don't Skip", "Skip"]),
        ("license", ["Terms and Conditions", "SOFTWARE LICENSE AGREEMENT FOR macOS Sequoia", "Agree", "Disagree"]),
        ("license, once more", ["Terms and Conditions", "I have read and agree to the macOS", "Agree", "Disagree"]),
        ("location", ["Enable Location Services", "Enable Location Services on this Mac", "Continue", "Back"]),
        ("no location, sure", ["Enable Location Services", "Are you sure you don’t want to", "Don’t Use", "Use Location Services", "Continue"]),
        ("time zone", ["Select Your Time Zone", "Closest City:", "Continue", "Back"]),
        ("analytics", ["Analytics", "V Share Mac Analytics with Apple", "Share crash and usage data with app developers", "Continue", "Back"]),
        ("screen time", ["Screen Time", "Weekly Reports", "Downtime and App Limits", "Continue", "Back"]),
        ("look", ["Choose Your Look", "Dark", "Light", "Auto", "Back", "Continue"]),
        ("updates", ["Update Mac Automatically", "Back", "Continue", "Only Download Automatically"]),
    ]

    @Test(arguments: screensOf15) func recipeOf15KnowsItsScreens(_ name: String, _ words: [String]) throws {
        try knows(15, name, words)
    }

    /// Text of real screens of macOS 26.6.2 at 1280×800. The names of screens without a button of their own are misread now and then.
    private static let screensOf26: [(String, [String])] = [
        ("hello", ["Jaût"]),
        ("language", ["Language", "English", "English (UK)", "English (Australia)"]),
        ("country", ["Select Your Country or Region", "United States", "Continue"]),
        ("migration", ["Transfer Your Data to This Mac", "Set up as new", "Continue"]),
        ("keyboard and languages", ["Written and Spoken Languages", "Preferred Languages", "Continue"]),
        ("accessibility", ["Accessibility", "Hearing", "Vision", "Cognitive", "Motor", "Not Now"]),
        ("data and privacy", ["Data & Privacy", "Continue"]),
        ("user", ["Create a Mac Account", "Full Name", "Account Name", "Password", "Verify Password", "Hint (Optional)", "Continue"]),
        ("creating the user", ["Create a Mac Account", "Creating account…", "Continue"]),
        ("Apple Account", ["Sign In to Your Apple Account", "Email or Phone Number", "Other Sign-In Options v", "Continue"]),
        ("Apple Account, the menu", ["Sign In to Your Apple Account", "Other Sign-In Options v", "Use Multiple Accounts", "• Sign in Later in Settings"]),
        ("no Apple Account, sure", ["Sign In to Your Apple Account", "Are you sure you want to skip", "Don't Skip", "Skip"]),
        ("license", ["Terms and Conditions", "Agree", "Disagree"]),
        ("license, once more", ["Terms and Conditions", "I have read and agree to the macOS", "Agree", "Disagree"]),
        ("age", ["Age Range", "Child", "12 or younger", "Teen", "13 to 17", "Adult", "18 or older"]),
        ("location", ["Enable Location Services", "Continue"]),
        ("no location, sure", ["Are you sure you don’t want to", "Don’t Use", "Use Location Services"]),
        ("time zone", ["Select Your Time Zone", "Continue"]),
        ("analytics", ["Analytics", "Share Mac Analytics with Apple", "Share crash and usage data with app developers", "Continue"]),
        ("screen time", ["Screen Time", "Weekly Reports", "Set Up Later", "Continue"]),
        ("FileVault", ["Your Mac is Ready for FileVault", "Turn On", "Not Now"]),
        ("no FileVault, sure", ["Your Mac is Ready for FileVault", "Mac Data Will Not Be", "Are you sure you want to continue", "without FileVault? You can manage", "Continue", "Cancel", "Not Now", "Turn On"]),
        ("look", ["Choose Your Look", "Dark", "Light", "Auto", "Continue"]),
        ("updates", ["opuate Mac Automaticare", "Continue", "Only Download Automatically"]),
    ]

    @Test(arguments: screensOf26) func recipeOf26KnowsItsScreens(_ name: String, _ words: [String]) throws {
        try knows(26, name, words)
    }

    /// Systems whose first start is not known. 16 to 25 never were.
    @Test func otherSystemsAreRefused() {
        let e = #expect(throws: ViyError.self) { try Recipe.setup(major: 16) }
        #expect(e?.hint == "It can with macOS 13, 14, 15, 26 and 27.")
        #expect(Recipe.systems(Locale(identifier: "de")) == "13, 14, 15, 26 und 27")
    }

    @Test(arguments: [("V Share Mac Analytics with Apple", 482.0), ("Share Mac Analytics with Apple", 502)]) func aFilledBoxIsFoundBesideItsTextOrInIt(_ words: String, _ x: Double) throws {
        // The screen of macOS 14.6.1: the box goes from 482 to 496.
        func screen(filled: Bool) throws -> CGImage {
            let c = try #require(CGContext(data: nil, width: 1280, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.setFillColor(red: 0.92, green: 0.92, blue: 0.92, alpha: 1); c.fill([CGRect(x: 0, y: 0, width: 1280, height: 800)])
            if filled { c.setFillColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1); c.fill([CGRect(x: 482, y: 800 - 383, width: 14, height: 14)]) }
            // The words in black.
            c.setFillColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1); c.fill([CGRect(x: 502, y: 800 - 382, width: 190, height: 11)])
            return try #require(c.makeImage())
        }
        let a = GuestDriver.boxArea(of: RecognizedText(text: words, frame: Rect(x: x, y: 370, width: 692 - x, height: 13)))
        func look(_ filled: Bool) throws -> ClosedRange<Int>? { GuestDriver.filled(try #require(try screen(filled: filled).cropping(to: CGRect(x: a.x, y: a.y, width: a.width, height: a.height)))) }
        #expect(try look(true).map { a.x + Double($0.lowerBound + $0.upperBound) / 2 } == 488.5 && look(false) == nil)
    }

    @Test func aFailureBeforeTheVMHasStartedIsToldAsItIs() {
        let error = GuestDriver(home: Home(url: URL(filePath: "/nowhere")), name: "x").failed("It did not start")
        #expect(error.message.hasPrefix("It did not start") && error.message.contains("no connection"))
    }

    /// Levels of gray from a picture of macOS 14.6.1: white menus on a bar that goes from 244 to 237.
    @Test func whiteWordsOnALightBarBecomeReadable() throws {
        let w = 640, h = 24
        func picture(words: Bool) throws -> CGImage {
            let c = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            let p = try #require(c.data).bindMemory(to: UInt8.self, capacity: w * h)
            for y in 0..<h { for x in 0..<w { p[y * w + x] = words && x % 60 < 6 && 6..<17 ~= y ? 254 : UInt8(244 - 7 * x / w) } }
            // The pointer over the bar.
            for y in 10..<20 { for x in 30..<38 { p[y * w + x] = 0 } }
            return try #require(c.makeImage())
        }
        func level(_ i: CGImage, _ x: Int, _ y: Int) throws -> Int { Int(try #require(i.dataProvider?.data as Data?)[y * i.bytesPerRow + x]) }
        let drawn = GuestDriver.drawnOut(try picture(words: true))
        #expect(try level(drawn, 62, 10) == 255 && level(drawn, 80, 10) < 120 && level(drawn, 630, 10) < 20 && level(drawn, 34, 15) == 0)
        #expect(try level(GuestDriver.drawnOut(picture(words: false)), 34, 15) == 0)
        #expect(GuestDriver.menu(of: "Finder", in: [t("Finder File Edit", 120, 12)]) != nil && GuestDriver.menu(of: "Finder", in: [t("Finder", 640, 400), t("Go Window", 90, 12)]) == nil)
    }

    /// Text of the windows that ask for the password at a start, at 1280×800.
    @Test func theLoginWindowsAreKnown() {
        func texts(_ words: [String]) -> [RecognizedText] { words.enumerated().map { t($1, 640, 200 + Double($0) * 25) } }
        let of13 = ["admin", "Enter Password", "Sleep", "Restart", "Shut Down"], of15 = ["Thursday, December 24", "admin", "Enter Password", "Your password is required to", "log in"]
        for window in [of13, of15] {
            #expect(GuestDriver.loginWindow(texts(window)))
            // With the password typed, the field says nothing.
            #expect(GuestDriver.stillAtLoginWindow(texts(window.filter { $0 != "Enter Password" })))
        }
        #expect(!GuestDriver.loginWindow(texts(["Finder", "File", "Edit"])) && !GuestDriver.stillAtLoginWindow(texts(["Finder", "File", "Edit"])))
    }

    @Test func waitsWhileTheMacCanNotReadTheScreen() throws {
        var pictures = 0, told = 0, late = 0.0
        let texts = try GuestDriver.patiently(5, pause: 0.01, tell: { told += 1 }, late: { late = $0 }) { pictures += 1; return pictures } read: {
            if $0 < 3 { throw ViyError(.internalError, "Text recognition failed.") }
            return [t("Finder", 70, 12)]
        }
        #expect(texts.count == 1 && pictures == 3 && told == 1 && late > 0)
        #expect(throws: ViyError.self) {
            try GuestDriver.patiently(0.03, pause: 0.01, tell: {}, late: { _ in }) { 1 } read: { _ in throw ViyError(.internalError, "Text recognition failed.") }
        }
    }
}
