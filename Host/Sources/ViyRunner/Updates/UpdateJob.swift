import Foundation
import ViyCore
import ViyProtocol

/// One installation, from the button in System Settings to the desktop of the new version. It goes on in the process of the VM, whoever asks about it.
///
/// Nobody is told by macOS how far it is, so each look puts together what can be seen: which parts of the guest tools are there, what build they
/// tell, whether the system was started anew, and what the panel or the screen shows.
@MainActor final class UpdateJob {
    /// Seconds without anything new before an update counts as failed. macOS needs up to 40 minutes for its restarts; slow disks need longer.
    /// 27.3.1 on an external SSD showed 98 % and "About 5 minutes remaining" for 51 minutes, while it checked its files and patched the rest.
    enum Limit { static let find = 180.0, sheet = 10.0, press = 180.0, download = 4 * 3600.0, idle = 1800.0, prepare = 45 * 60.0, silent = 90 * 60.0, desktop = 20 * 60.0, old = 180.0, quiet = 12.0; static let presses = 5 }

    private let desk: any UpdateDesk, run: SettingsRun
    private(set) var progress: UpdateProgress
    /// The change that brought the last new phase.
    private(set) var phaseChange = 0
    private let began = ContinuousClock.now
    private var task: Task<Void, Never>?
    var onPhase: (UpdateProgress) -> Void = { _ in }

    init(_ desk: any UpdateDesk, _ guide: SettingsGuide, from: MacBuild, _ offer: MacOffer, pace: Double = 1) {
        self.desk = desk; progress = UpdateProgress(from: from, offer: offer)
        run = SettingsRun(desk, guide, asks: UpdatePanel.asks, agents: UpdatePanel.agents, limit: 8 * 3600, code: .updateFailed, pace: pace)
    }

    /// As it is now, with the time that has passed.
    var state: UpdateProgress { progress.at(passed) }
    private var passed: Double { (began.duration(to: .now) / .seconds(1)).rounded() }

    private func change(_ edit: (inout UpdateProgress) -> Void) {
        var p = progress
        edit(&p)
        guard p != progress else { return }
        p.change += 1; p.seconds = passed
        let new = p.phase != progress.phase
        if new { phaseChange = p.change }
        progress = p
        if new { log("update: \(p.line)"); onPhase(p) }
    }
    private func go(to phase: UpdateProgress.Phase) { change { if $0.phase != phase { $0.phase = phase; $0.percent = nil; $0.note = nil } } }

    func start() { task = Task { await work() } }
    func work() async {
        do { try await install() } catch {
            let e = error as? ViyError ?? ViyError(.updateFailed, "\(error)")
            var told = ViyError(.updateFailed, e.message, hint: e.hint)
            // Who is asked to do something about it needs to know which code it was.
            if [.credentialNotFound, .personInControl, .accessibilityNotGranted].contains(e.code) { told = e }
            if !run.steps.isEmpty { told.message += "\nDone so far: \(run.steps.joined(separator: " → "))." }
            if desk.sessionHello != nil { told.message += "\nOn the screen: \(await run.screen())" }
            change { $0.phase = .failed; $0.percent = nil; $0.note = nil; $0.error = told }
        }
    }

    /// When the current state of things began; a limit counts from there.
    private var since = (what: "", at: 0.0)
    private func seconds(_ what: String) -> Double {
        if since.what != what { since = (what, run.clock.now) }
        return run.clock.now - since.at
    }

    private func install() async throws {
        let boot = try await bootID()
        try await desk.inTurn { [self] in try await begin() }
        go(to: .downloading)
        var boots = boot, wasAway = false, logins = 0, looked = run.clock.now
        while true {
            try await run.pause(progress.phase == .downloading ? 3 : 1)
            guard let root = desk.rootHello else {
                // Not at once: the link may break for a moment without a restart.
                wasAway = true
                let silent = seconds("away")
                guard silent < Limit.silent else { throw run.failed("The VM restarted and has said nothing for \(Int(silent / 60)) minutes.", hint: "See what its screen shows: viy screenshot <vm>") }
                if silent > 5 { go(to: .restarting) }
                // macOS writes the time that is left under its bar, and nothing else tells it.
                if progress.phase == .restarting, run.clock.now - looked > 20 { looked = run.clock.now; let words = try? await desk.source.texts(in: nil, enough: { $0.contains { $0.text.contains("remaining") } }); change { p in if let t = words?.first(where: { $0.text.contains("remaining") }) { p.note = t.text } } }
                continue
            }
            let now = MacBuild(version: root.os ?? "", build: root.build)
            if now != progress.from {
                go(to: .starting)
                if let s = desk.sessionHello, s.build == root.build { return try await finish(now) }
                guard seconds("new") < Limit.desktop else { throw run.failed("\(now.words) runs, but nobody is logged in and its desktop does not come.", hint: "See what its screen shows: viy screenshot <vm>") }
                try await logIn(&logins)
                continue
            }
            if wasAway { do { boots = try await bootID(); wasAway = false } catch let e as ViyError where Self.passing(e) { continue } }
            if boots != boot {
                // Started anew, but still the old one. Once more it may restart, so this is not yet the end.
                guard seconds("old") < Limit.old else { throw run.failed("The VM restarted and still has \(now.words). macOS gave the update up.", hint: "What macOS says about it: viy exec <vm> --root -- /usr/bin/grep -i error /var/log/install.log") }
                try await logIn(&logins)
            } else if desk.sessionHello == nil {
                guard seconds("out") < Limit.prepare else { throw run.failed("The user was logged out \(Int(Limit.prepare / 60)) minutes ago, and macOS does not restart.") }
                if seconds("out") > 2 { go(to: .preparing) }
            } else { go(to: .downloading); try await watch() }
        }
    }

    private static func passing(_ e: ViyError) -> Bool { [.guestNotConnected, .timeout, .staleRef, .windowNotFound, .personInControl].contains(e.code) }

    private func bootID() async throws -> String {
        let r = try await desk.asRoot(["/usr/sbin/sysctl", "-n", "kern.bootsessionuuid"], timeout: 20)
        guard r.status == 0, !r.output.isEmpty else { throw run.failed("macOS did not say when it was started: \(r.errors.prefix(200))") }
        return r.output
    }

    private func panel() async throws -> UpdatePanel { UpdatePanel(try await run.elements(SettingsRun.settings), progress.offer) }

    // MARK: Through System Settings

    private enum Found { case button(ElementInfo), goesOn }

    private func begin() async throws {
        try await run.clearTheWay()
        try await run.open(UpdatePanel.link)
        var checked = false, opened = 0, last = -Limit.sheet, said: String?
        let found = try await run.poll(Limit.find) { () -> Found? in
            let p = try await panel()
            if let b = p.button { return .button(b) }
            // An installation that macOS began itself, or an earlier try.
            if p.progress != nil { return .goesOn }
            said = p.failure
            // The panel moves while macOS looks for updates, so a click may land beside it.
            if let b = p.details {
                if opened < 3, run.clock.now - last > Limit.sheet { opened += 1; last = run.clock.now; run.did("More Info of \(progress.offer.title)"); try await follow(b) }
            } else if let b = p.check, !checked { checked = true; run.did("Check for Updates"); try await run.push(b); try await run.pause(1) }
            return nil
        }
        if case .goesOn = found { return }
        guard case .button(var button) = found else { throw run.failed("System Settings shows no button that installs \(progress.offer.title)." + (said.map { " It says: \($0)" } ?? "")) }
        for _ in 0..<3 {
            run.did("\(button.name ?? "the button") for \(progress.offer.title)"); try await run.push(button)
            // Nothing came of the press, or something is on its way.
            var quiet: Double?
            let went = try await run.poll(Limit.press) { () -> Bool? in
                guard desk.sessionHello != nil else { return true }
                if try await lead() { quiet = nil; return nil }
                // Closed by somebody: `watch` opens it again and sees how far it is.
                guard await run.shows(SettingsRun.settings) else { return true }
                let p = try await panel()
                if p.progress != nil { return true }
                if let f = p.failure { throw run.failed("macOS says: \(f)") }
                guard p.sheet == nil, let again = p.button else { quiet = nil; return nil }
                button = again
                let first = quiet ?? run.clock.now
                quiet = first
                return run.clock.now - first > Limit.quiet ? false : nil
            }
            if went == true { return }
            guard went == false else { break }
        }
        throw run.failed("macOS did not begin the installation.")
    }

    /// In macOS 14 "More Info…" is a link at the end of a sentence. Accessibility tells the sentence as one button that can't be pressed, and a click
    /// on the words before the link does nothing.
    private func follow(_ b: ElementInfo) async throws {
        guard !b.actions.contains(ElementAction.press.rawValue) else { return try await run.push(b) }
        // Scrolls to it, if it has to be. Then it lies somewhere else.
        try await run.input([.moveTo(ElementTarget(ref: b.ref), ms: Int(5_000 * run.clock.pace))])
        guard let f = try await panel().details?.frame else { return }
        try await run.input([.click(x: f.x + f.width - min(25, f.width / 2), y: f.y + f.height - min(7, f.height / 2))])
    }

    /// The password, the license, and what else is asked on the way. True when something was done.
    private func lead() async throws -> Bool {
        if try await run.password() { return true }
        guard let b = try await panel().next else { return false }
        run.did(b.name ?? "the next button"); try await run.push(b); try await run.pause(1)
        return true
    }

    /// How often the button for the restart was pressed.
    private var presses = 0

    /// One look at the download. What it needs of the screen has a turn of its own, so nothing waits for hours.
    private func watch() async throws {
        do {
            guard await run.shows(SettingsRun.settings) else {
                // Somebody has closed it. The download goes on without it, but the button for the restart is there.
                guard seconds("closed") > 5 else { return }
                return try await desk.inTurn { [self] in try await run.open(UpdatePanel.link); _ = seconds("opened") }
            }
            let p = try await panel(), going = p.progress
            if let f = p.failure, going == nil { throw run.failed("macOS says: \(f)") }
            if let going { change { $0.percent = going.percent; $0.note = going.note } }
            if going == nil, p.button != nil || p.next != nil {
                try await desk.inTurn { [self] in
                    guard desk.sessionHello != nil, try await !lead() else { return }
                    // Downloaded: now it says "Restart Now". Looked for again, because the turn may have been waited for.
                    guard let b = try await panel().button else { return }
                    guard presses < Limit.presses else { throw run.failed("\(b.name ?? "The button") was pressed \(presses) times, and macOS does nothing.") }
                    presses += 1
                    run.did("\(b.name ?? "the button") for \(progress.offer.title)"); try await run.push(b)
                    _ = try await run.poll(20) { () -> Bool? in
                        guard desk.sessionHello != nil else { return true }
                        return try await lead() ? nil : try await panel().button == nil ? true : nil
                    }
                }
                return
            }
            let quiet = seconds("downloading \(going?.percent ?? -1) \(going?.note ?? "")")
            guard quiet < (going == nil ? Limit.idle : Limit.download) else { throw run.failed("Nothing has moved for \(Int(quiet / 60)) minutes.") }
        } catch let e as ViyError where Self.passing(e) {
            // The user is being logged out, or a person looks around: both end by themselves. Someone in control keeps it as long as they want.
            if e.code == .personInControl { change { $0.note = "a person controls the VM" } } else { guard seconds("no answer") < Limit.idle else { throw e } }
        }
    }

    // MARK: After the restarts

    /// With automatic login nobody asks for it; after some updates macOS asks once all the same.
    private func logIn(_ tries: inout Int) async throws {
        guard tries < 2, desk.sessionHello == nil, await desk.waitsForLogin() else { login = nil; return }
        let there = login ?? run.clock.now
        login = there
        guard run.clock.now - there > 15 else { return }
        login = nil; tries += 1
        do { try await desk.inTurn { [self] in try await desk.logIn() }; run.did("password at the login window") } catch let e as ViyError where Self.passing(e) || e.code == .notSecureField {}
    }
    private var login: Double?

    private func finish(_ now: MacBuild) async throws {
        // The session answers before its desktop is there, and the login still goes on under a window that takes the clicks.
        _ = try? await run.poll(Limit.desktop) { () -> Bool? in let s = await desk.source.status(brief: false); return FirstClick.covered(s.windows ?? [], width: s.display.width, height: s.display.height) ? nil : true }
        let s = try? await run.poll(60) { () -> VMStatus? in let s = await desk.source.status(brief: false); return s.state == .guestReady && s.accessibility != nil && s.activeApp != nil ? s : nil }
        // After another major version macOS may ask some of its first questions again.
        let asks = s?.activeApp.map { $0.isCalled("com.apple.SetupAssistant") || $0.isCalled("Setup Assistant") } == true
        change { p in
            p.phase = .done; p.to = now; p.percent = nil; p.accessibility = s?.accessibility
            p.note = asks ? "Setup Assistant is in front and waits for somebody." : nil
        }
    }
}
