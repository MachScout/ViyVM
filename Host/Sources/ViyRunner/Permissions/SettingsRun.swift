import Foundation
import ViyCore
import ViyProtocol

/// Seconds since such a way began. Tests make the pauses shorter, and there only the pauses count: a Mac that is overloaded changes nothing then.
@MainActor final class RunClock {
    let pace: Double
    private let began = ContinuousClock.now
    private var paused = 0.0
    init(pace: Double) { self.pace = pace }

    var now: Double { pace == 1 ? began.duration(to: .now) / .seconds(1) : paused }
    func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds * pace)); paused += seconds }
}

/// One way through System Settings: what all permissions, and updates of macOS, have in common. The steps go by what is on the screen now, because the
/// password, for example, is not asked for each time.
@MainActor final class SettingsRun {
    static let settings = "com.apple.systempreferences", agent = "com.apple.SecurityAgent", notes = "com.apple.UserNotificationCenter"
    /// The first opening of System Settings took 44 s on a slow disk.
    static let patience = 90.0

    let desk: any PermissionDesk, guide: SettingsGuide, on: Bool
    /// Questions for the password that belong to this way, word for word, and the programs that may ask them.
    private let asks: [String], agents: [String], code: ViyError.Code
    /// The application as macOS writes it into its questions, once it is known.
    var app: String?
    let clock: RunClock
    private(set) var steps: [String] = []
    private let limit: Double
    /// The permission covers what macOS may be asking about the files that this application wants.
    private let coversFiles: Bool

    convenience init(_ desk: any PermissionDesk, _ guide: SettingsGuide, _ permission: PermissionKind, on: Bool, pace: Double = 1) {
        self.init(desk, guide, asks: guide.questions[permission].map { [$0] } ?? [], limit: PermissionRequest.limit, code: .permissionNotChanged, on: on, coversFiles: on && permission == .fullDiskAccess, pace: pace)
    }
    init(_ desk: any PermissionDesk, _ guide: SettingsGuide, asks: [String], agents: [String] = [agent], limit: Double, code: ViyError.Code, on: Bool = true, coversFiles: Bool = false, pace: Double = 1) {
        self.desk = desk; self.guide = guide; self.asks = asks; self.agents = agents; self.code = code; self.on = on; self.limit = limit; self.coversFiles = coversFiles
        clock = RunClock(pace: pace)
    }

    func did(_ step: String) { steps.append(step); log("settings: \(step)") }
    func pause(_ seconds: Double) async throws { try await clock.pause(seconds) }

    /// Looks until there is an answer or the time is out. What fails only for a moment is asked again.
    func poll<T>(_ within: Double, _ look: () async throws -> T?) async throws -> T? {
        let until = min(limit, clock.now + within)
        var last: ViyError?
        repeat {
            do { if let t = try await look() { return t }; last = nil } catch let e as ViyError where [.staleRef, .timeout, .windowNotFound, .guestNotConnected].contains(e.code) { last = e }
            try await pause(0.1)
        } while clock.now < until
        if let last { throw last }
        guard clock.now < limit else { throw failed("There was no time left.") }
        return nil
    }

    func failed(_ why: String, hint: String? = nil) -> ViyError { ViyError(code, why, hint: hint) }

    // MARK: Looking

    /// All windows of an application; empty when it does not run. A list with holes would make something look gone.
    func elements(_ app: String) async throws -> ElementTree {
        let l = try await desk.source.elements(ElementsRequest(app: app, limit: 5000, seconds: 5))
        guard l.truncated.isEmpty, l.unresponsive.isEmpty else { throw ViyError(.timeout, "\(app) did not show all of its elements.") }
        return ElementTree(l.all)
    }
    func settings() async throws -> [ElementInfo] { try await elements(Self.settings).elements }

    /// Processes that show questions of macOS come and go, so only those with a window are asked.
    func shows(_ app: String) async -> Bool { await desk.source.status(brief: false).windows?.contains { $0.app.bundleID == app || $0.app.name == app.split(separator: ".").last.map(String.init) } == true }

    /// The program that shows a question for the password now.
    private func asking() async -> String? { for a in agents where await shows(a) { return a }; return nil }

    static func isOn(_ e: ElementInfo) -> Bool { e.value == .int(1) || e.value == .bool(true) }
    static func says(_ e: ElementInfo) -> String? { e.role == "StaticText" ? e.value?.string ?? e.name : nil }

    /// A name the way macOS puts it into a sentence: "Probe" is not "Probe Helper".
    static func quoted(_ name: String) -> String { "“\(name)”" }

    /// The switch of a row, by its identifier or as the next one after the name: not all lists have identifiers.
    func toggle(_ names: [String], in all: [ElementInfo]) throws -> ElementInfo? {
        let known = all.filter { e in e.role == "CheckBox" && names.contains { e.identifier == "\($0)_Toggle" } }
        // An application and its extension may have one name and share a row.
        return try only(known.isEmpty ? Set(all.indices.filter { Self.says(all[$0]).map(names.contains) == true }.compactMap { i in all[i...].firstIndex { $0.role == "CheckBox" } }).sorted().map { all[$0] } : known, names[0])
    }
    /// Which of two rows with one name is meant can't be seen.
    func only(_ rows: [ElementInfo], _ name: String) throws -> ElementInfo? {
        guard rows.count < 2 else { throw failed("System Settings shows \(rows.count) entries called \(name), and nothing tells which one is meant. None was changed.", hint: "Remove or rename the other application, then call this again.") }
        return rows.first
    }

    // MARK: Acting

    /// Switches in some lists can't be pressed through Accessibility.
    func push(_ e: ElementInfo) async throws {
        if e.actions.contains(ElementAction.press.rawValue) {
            // System Settings may be too busy to answer, and then it often did what was asked: what comes next is looked for either way.
            do { return try await desk.source.act(ElementActionRequest(ref: e.ref, action: .press)) } catch let error as ViyError where error.code == .timeout { return log("settings: no answer to a press of \(e.name ?? e.role)") }
        }
        try await click(e)
    }
    func click(_ e: ElementInfo) async throws { try await input([.clickElement(ElementTarget(ref: e.ref), ms: Int(3_000 * clock.pace))]) }

    /// Mouse and keys go to what is in front, and the application that wants the permission may have put its window there.
    /// So this is looked at before each piece, and nothing is sent when System Settings is not in front.
    func input(_ actions: [InputAction]) async throws {
        for a in actions { try await comeForward(); try await desk.input([a]) }
    }
    private func comeForward() async throws {
        for n in 0..<5 {
            if await asking() != nil { _ = try await question(); throw ViyError(.timeout, "macOS asks for the password now.") }
            if await desk.source.status(brief: false).activeApp?.isCalled(Self.settings) == true { return }
            guard n < 4 else { break }
            _ = try await allowFiles()
            _ = try await desk.run(["/usr/bin/open", "-b", Self.settings])
            _ = try await poll(3) { await desk.source.status(brief: false).activeApp?.isCalled(Self.settings) == true ? true : nil }
        }
        throw failed("System Settings does not come to the front; \(await desk.source.status(brief: false).activeApp?.name ?? "something else") is there. No keys were sent.", hint: "If macOS asks something on the screen, answer it, then call this again.")
    }

    func close() async throws { _ = try await desk.run(["/usr/bin/pkill", "-x", "System Settings"]) }

    /// From the beginning: an open sheet or another section would be in the way.
    func open(_ link: String) async throws {
        try await close()
        _ = try await poll(5) { await desk.source.status(brief: false).apps?.contains { $0.isCalled(Self.settings) } == false ? true : nil }
        // For a moment after it is gone from the list macOS still sends the link to the one that ends, and says -600: no such process.
        // 13.6 writes "Code=-600", 27.3.1 "error -600".
        var refused = ""
        guard try await poll(5, {
            let r = try await desk.run(["/usr/bin/open", link])
            if r.status == 0 { return true }
            refused = r.errors.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ["error -600", "Code=-600"].contains(where: refused.contains) else { throw failed("System Settings did not open: \(refused)") }
            return nil
        }) == true else { throw failed("System Settings did not open: \(refused)") }
    }

    /// Questions that an earlier try left on the screen, and notes that only point to System Settings: they lie over what is needed.
    /// A question of somebody else ends the call.
    func clearTheWay() async throws {
        _ = try await poll(5) { () -> Bool? in
            if let old = try await question(guide.questions.values.map { $0 }) {
                guard let cancel = old.first(where: { $0.role == "Button" && $0.name == "Cancel" }) else { return nil }
                did("Cancel of an old question"); try await push(cancel)
                return nil
            }
            if try await allowFiles() { return nil }
            return try await dismissNote() ? nil : true
        }
    }

    /// The question of this application about files, such as one that a command of `viy exec` has left. On 13.6 System Settings does not come to the
    /// front while it is there. The permission says yes to all of it, so this is no other answer. macOS takes a click there and no press through
    /// Accessibility. When the question is gone, the next one may come at once.
    private func allowFiles() async throws -> Bool {
        guard coversFiles, let app, await shows(Self.notes) else { return false }
        let tree = try await elements(Self.notes), all = tree.elements
        for w in all.indices where all[w].isWindow {
            let inside = tree.inside(w).map { all[$0] }
            guard inside.contains(where: { Self.says($0).map { s in ["files ", "data from other apps"].contains { s.hasPrefix(Self.quoted(app) + " would like to access " + $0) } } == true }),
                  let allow = inside.first(where: { $0.role == "Button" && ["OK", "Allow"].contains($0.name) }) else { continue }
            // Another question may lie over it. That is no reason to stop: since macOS 14 System Settings comes to the front all the same.
            do { try await desk.input([.clickElement(ElementTarget(ref: allow.ref), ms: Int(1_000 * clock.pace))]) } catch let e as ViyError where e.code != .personInControl { continue }
            // The ref is of this window: a question that comes next has others.
            if try await poll(2, { await shows(Self.notes) ? try await elements(Self.notes).elements.contains { $0.ref == allow.ref } ? nil : true : true }) == true { did("\(allow.name!) of the question about files") }
            return true
        }
        return false
    }

    /// The note comes some time after the application has asked, so also in the middle of the way. True when there was one of this application.
    func dismissNote() async throws -> Bool {
        guard let app, await shows(Self.notes) else { return false }
        let tree = try await elements(Self.notes), all = tree.elements
        for w in all.indices where all[w].isWindow {
            let inside = tree.inside(w).map { all[$0] }
            guard inside.contains(where: { $0.name == "Open System Settings" }), inside.contains(where: { Self.says($0).map { $0.contains(Self.quoted(app)) && $0.contains("extension") } == true }),
                  let ok = inside.first(where: { $0.role == "Button" && $0.name == "OK" }) else { continue }
            did("OK of the note about the extension"); try await push(ok)
            return true
        }
        return false
    }

    /// What is inside the window of SecurityAgent that asks for this change; nil when it shows none, or not yet all of it.
    /// Any program can ask for an administrator there, and Return would grant it. So only a question known word for word is ours,
    /// and with another one open nothing more is done.
    private func question(_ words: [String]? = nil) async throws -> [ElementInfo]? {
        guard let agent = await asking() else { return nil }
        let ours = words ?? asks
        let tree = try await elements(agent), all = tree.elements
        var found: [ElementInfo]?
        for w in all.indices where all[w].isWindow && all[w].role != "Sheet" {
            let inside = tree.inside(w).map { all[$0] }, texts = inside.compactMap(Self.says).filter { !$0.isEmpty }
            guard !texts.isEmpty, inside.contains(where: { $0.role == "Button" }) else { continue }
            // A program can have macOS show any sentence there, also one of ours. Seen on 13.6: above it macOS writes the name of who asks,
            // and in the questions of macOS that is how the sentence begins.
            let ourOwn = texts.firstIndex(where: ours.contains).map { i in texts[..<i].allSatisfy { texts[i].hasPrefix($0 + " ") } } == true
            guard ourOwn else {
                throw failed("Another question of macOS is on the screen, and it was left alone: \(texts.prefix(3).map { "\"\($0.prefix(200))\"" }.joined(separator: " "))", hint: "It is not about this. When it is answered or cancelled, call this again.")
            }
            found = inside
        }
        return found
    }

    /// In System Settings itself or in a window of SecurityAgent.
    private func passwordField() async throws -> ElementInfo? {
        func secure(_ all: [ElementInfo]) -> ElementInfo? { all.first { $0.states.contains("secure") } }
        // First there: while its question is open, System Settings itself may not answer.
        if await asking() != nil { return try await question().flatMap(secure) }
        return try await secure(settings())
    }

    /// Types the password if it is asked for.
    func password() async throws -> Bool {
        guard var field = try await passwordField() else { return false }
        for n in 1... {
            do {
                // The note about an extension may come right now and take the keyboard.
                if try await dismissNote() { try await pause(0.3) }
                if await asking() == nil { try await comeForward() }
                let r = try await desk.typePassword(field.ref)
                if r.outcome == .typed, r.submitted { break }
                guard n < 5 else { throw failed("The focus moved away from the password field each time.") }
            // The window may still be opening.
            } catch let e as ViyError where n < 5 && [.notSecureField, .noEditableField, .staleRef].contains(e.code) {}
            try await pause(0.5)
            guard let again = try await passwordField() else { return true }
            field = again
        }
        did("password")
        guard try await poll(20, { try await passwordField() == nil ? true : nil }) == true else {
            throw failed("macOS did not accept the password that is saved for the user of this VM.", hint: "A person has to correct it: viy credentials list, then viy credentials set <account> --field password")
        }
        return true
    }

    /// What a person would see now, for an error: texts of sheets and of questions, and what can be pressed.
    func screen() async -> String {
        var out: [String] = []
        for app in [Self.settings] + agents + [Self.notes] {
            if app != Self.settings, await !shows(app) { continue }
            guard let tree = try? await elements(app), !tree.elements.isEmpty else { continue }
            let all = tree.elements, sheet = all.lastIndex { $0.role == "Sheet" }
            let part = sheet.map { s in tree.inside(s).map { all[$0] } } ?? (app == Self.settings ? [] : all)
            let title = all.first { $0.isWindow }?.name ?? ""
            let texts = part.compactMap(Self.says).filter { !$0.isEmpty }.prefix(3).map { "\"\($0.prefix(120))\"" }
            let buttons = part.filter { $0.role == "Button" && $0.name?.isEmpty == false }.prefix(8).map { $0.name! + ($0.states.contains("disabled") ? " (disabled)" : "") }
            out.append("\(app.split(separator: ".").last!) \"\(title)\"" + (sheet == nil ? "" : ", a sheet") + (texts.isEmpty ? "" : ": " + texts.joined(separator: " ")) + (buttons.isEmpty ? "" : ", buttons \(buttons.joined(separator: ", "))"))
        }
        return out.isEmpty ? "nothing of System Settings" : out.joined(separator: "; ")
    }
}
