import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

/// A Mac that is updated. Its panel is made up after the names that System Settings of 27.4 holds; no real update was seen when this was written.
@MainActor private final class UpdatingMac: UpdateDesk, WaitSource {
    enum Step { case idle, license, password, loading, ready, leaving, out, away, fresh, desktop }
    var system = MacBuild(version: "26.4", build: "25E10"), target = MacBuild(version: "27.4", build: "26D5036l")
    var values: [String: String] = [:], capabilities: [Capability] = [.asRoot, .identifiers], disk: Int64 = 60_000_000, macSpace: Int64? = 100_000_000_000
    /// What goes otherwise than usual.
    var license = true, savedPassword = true, rightPassword = true, asksAtLogin = false, givesUp = false, lost = 0, failure: String?, foreign: String?, closes = false, deaf = false, slowScan = 0, offline = false, both = false, person = 0, agentAsks = false, accessibility = true
    /// So many looks long the login goes on under a window of loginwindow, as after the update from 27.3.1 to 27.4.
    var cover = 0
    /// The panel of macOS 14: a newer macOS first, and what is wanted behind a link at the end of a sentence. `misses` clicks come to nothing.
    var link = false, misses = 0
    private(set) var isOpened = false, clicks = 0
    private static let sentence = Rect(x: 528, y: 663, width: 414, height: 14)
    private(set) var step = Step.idle, typed = 0, logins = 0, scans = 0, commands: [String] = [], wrong = false, turns = 0
    private var boot = 1, loaded = 0.0, looks = 0, isOpen = false, acts: [String: () -> Void] = [:], refs = 0
    private var next: Step?

    var source: any WaitSource { self }
    /// Steps without anybody's doing last for some looks, as if the Mac were at work. Not for some time: how often one looks in it depends on the load.
    private func go() {
        looks += 1
        guard looks > 12 else { return }
        switch step {
        case .leaving: set(.out)
        case .out: set(.away)
        case .away: boot += 1; if !givesUp { system = target }; set(.fresh)
        case .fresh where !asksAtLogin: set(.desktop)
        default: break
        }
    }
    private func set(_ s: Step) { step = s; looks = 0 }

    private func hello(_ role: PeerRole) -> Hello { Hello(role: role, version: "0.1.0", os: system.version, build: system.build, capabilities: capabilities) }
    var rootHello: Hello? { go(); return step == .away ? nil : hello(.root) }
    var sessionHello: Hello? { go(); return [.out, .away, .fresh].contains(step) ? nil : hello(.session) }

    // MARK: Programs

    func asRoot(_ c: [String], timeout: Double) async throws -> ExecResult {
        guard step != .away else { throw GuestConnection.gone }
        func ok(_ s: String = "", _ status: Int32 = 0) -> ExecResult { ExecResult(status: status, output: s, errors: status == 0 ? "" : "no") }
        commands.append(c.dropFirst().joined(separator: " "))
        switch URL(filePath: c[0]).lastPathComponent {
        case "defaults" where c[1] == "export": return ok(String(decoding: try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0), as: UTF8.self))
        case "defaults" where c[1] == "write": values[c[3]] = c[5]; return ok()
        case "defaults": return ok("", values.removeValue(forKey: c[3]) == nil ? 1 : 0)
        case "killall": return ok("", 1)
        case "df": return ok("Filesystem 1024-blocks Used Available Capacity iused ifree %iused Mounted on\n/dev/disk3s5 100000000 1 \(disk) 1% 1 1 1% /System/Volumes/Data\n")
        case "sysctl": return ok("boot-\(boot)\n")
        case "softwareupdate":
            scans += 1
            if offline { return ok("Finding available software\nScan finished with error: offline") }
            guard values.count == 2, scans > slowScan else { return ok("Finding available software\nNo new software available.\n") }
            return ok("Software Update found the following new or updated software:\n* Label: \(title)-\(target.build!)\n\tTitle: \(title), Version: \(target.version), Size: 8000000KiB, Recommended: YES, Action: restart, \n")
        default: return ok("", 127)
        }
    }
    private var title: String { "macOS \(target.version) Beta" }
    func run(_ c: [String]) async throws -> ExecResult {
        if c[0].hasSuffix("pkill") { isOpen = false } else if c[1] != "-b" { isOpen = true }
        return ExecResult(status: 0, output: "", errors: "")
    }
    func inTurn(_ job: @escaping @MainActor () async throws -> Void) async throws { turns += 1; try await job() }

    // MARK: The panel

    private func e(_ depth: Int, _ role: String, _ name: String? = nil, id: String? = nil, value: JSONValue? = nil, states: [String] = [], _ act: (() -> Void)? = nil) -> ElementInfo {
        refs += 1
        acts["e-\(refs)"] = act
        return ElementInfo(ref: "e-\(refs)", depth: depth, role: role, name: name, identifier: id, value: value, states: states, actions: act != nil ? ["press"] : [], frame: Rect(x: 0, y: 0, width: 9, height: 9))
    }
    private func text(_ depth: Int, _ s: String) -> ElementInfo { e(depth, "StaticText", value: .string(s)) }
    private var behindALink: [ElementInfo] {
        var more = e(1, "Button", "Once downloaded, this update will take about 20 minutes to install. More Info…", id: "UpdatesAvailableInstallLaterView.MoreInfoText")
        more.frame = Self.sentence
        return [text(1, "macOS 28"), e(1, "Button", "Upgrade Now") { self.wrong = true }, e(1, "Heading", "Also available"), text(1, "\(title) and 1 more…"), more]
    }

    private var settings: [ElementInfo] {
        guard isOpen else { return [] }
        var all = [e(0, "Window", "Software Update", id: "Main")]
        if both { all += [text(1, "macOS Tahoe 26.5"), text(1, "4.2 GB"), e(1, "Button", "Update Now") { self.wrong = true }] }
        if link, step == .idle {
            all += behindALink
            guard isOpened else { return all }
            all += [e(1, "Sheet"), e(2, "Heading", "Available Updates")]
        }
        switch step {
        case .idle, .license, .password:
            let d = link && step == .idle ? 2 : 1
            all += [text(d, title), text(d, "8 GB"), e(d, "Button", "Upgrade Now", id: "InstallNowButton") {
                self.lost -= 1
                if self.lost < 0 { self.set(self.license ? .license : .password) }
            }]
            if let failure, step == .idle, lost < 1 { all.append(text(1, failure)) }
        case .loading:
            loaded += 0.2
            if loaded > 1 { set(.ready) } else { all += [text(1, title), e(1, "ProgressIndicator", id: "InstallingView.ProgressView", value: .double(loaded)), text(1, "About \(Int(6 - loaded * 5)) minutes remaining")] }
            if closes, loaded > 0.5 { closes = false; isOpen = false }
        case .ready: all += [text(1, title), e(1, "Button", "Restart Now") { if !self.deaf { self.set(.password); self.next = .leaving } }]
        default: break
        }
        if step == .license { all += [e(1, "Sheet"), text(2, "Software License Agreement for macOS"), e(2, "Button", "Disagree") { self.wrong = true }, e(2, "Button", "Agree", id: "LicenseAgreementView.AgreeButton") { self.set(.password) }] }
        if step == .password, !agentAsks { all += [e(1, "Sheet"), text(2, "Enter your password to allow this."), secret(2)] }
        return all
    }
    private func secret(_ d: Int) -> ElementInfo { e(d, "TextField", "Password", states: ["secure"]) }
    private var agent: [ElementInfo] {
        if let foreign { return [e(0, "Window"), text(1, foreign), secret(1), e(1, "Button", "OK") { self.wrong = true }] }
        return [e(0, "Window"), text(1, "Software Update is trying to authenticate user."), secret(1), e(1, "Button", "Use Password…") {}]
    }

    func elements(_ r: ElementsRequest) async throws -> ElementList {
        guard sessionHello != nil else { throw GuestConnection.gone }
        return ElementList(elements: r.app == SettingsRun.settings ? settings : agent)
    }
    func status(brief: Bool) async -> VMStatus {
        var s = VMStatus(name: "vm", state: .guestReady, display: Rect(x: 0, y: 0, width: 100, height: 100), screenSource: nil)
        guard sessionHello != nil else { return s }
        func window(_ id: String) -> WindowInfo { WindowInfo(id: "w1", app: AppInfo(pid: 1, name: id, bundleID: id), title: "", frame: s.display, layer: 0) }
        s.accessibility = accessibility
        s.apps = isOpen ? [AppInfo(pid: 1, name: "System Settings", bundleID: SettingsRun.settings)] : []
        s.activeApp = step == .desktop ? AppInfo(pid: 2, name: "Setup Assistant", bundleID: "com.apple.SetupAssistant") : s.apps?.first
        if step == .desktop, cover > 0 { cover -= 1; s.state = .running; s.windows = [window("com.apple.loginwindow")]; return s }
        s.windows = (isOpen ? [window(SettingsRun.settings)] : []) + (step == .password && agentAsks || step == .password && foreign != nil ? [window("com.apple.LocalAuthentication.UIAgent")] : [])
        return s
    }
    func texts(in region: Rect?, enough: @escaping @Sendable ([RecognizedText]) -> Bool) async throws -> [RecognizedText] { [RecognizedText(text: "About 12 minutes remaining", frame: Rect(x: 0, y: 0, width: 9, height: 9))] }
    let events = EventLog(run: "r"), networkCursor: String? = nil
    func network(_ c: WaitCondition, since: String) throws -> WaitFound? { nil }
    func glance() async -> (cells: [UInt8], columns: Int)? { nil }

    // MARK: The person

    func act(_ r: ElementActionRequest) async throws {
        guard let a = acts[r.ref] else { throw ViyError(.staleRef, "gone") }
        if step == .ready, person > 0 { person -= 1; throw Control.refusal }
        a()
    }
    func input(_ actions: [InputAction]) async throws {
        for a in actions {
            switch a {
            case .moveTo(_, _) where link: break
            case .click(let x, let y, _, _, _) where link:
                clicks += 1
                // Only the last words are the link.
                guard Self.sentence.contains((x, y)), x > Self.sentence.maxX - 59 else { Issue.record("a click beside the link, at \(x),\(y)"); continue }
                misses -= 1
                if misses < 0 { isOpened = true }
            default: Issue.record("mouse or keys")
            }
        }
    }
    func checkPassword() async throws { guard savedPassword else { throw ViyError(.credentialNotFound, "no password") } }
    func typePassword(_ ref: String) async throws -> TypeCredentialResult {
        typed += 1
        if rightPassword { set(next ?? .loading); next = nil }
        return .init(outcome: .typed, secure: true, submitted: true)
    }
    func waitsForLogin() async -> Bool { step == .fresh && asksAtLogin }
    func logIn() async throws { logins += 1; set(.desktop) }

    // MARK: What is checked

    var updates: MacUpdates { MacUpdates(desk: self, pace: 0.01) }
    func beta() async throws -> UpdateStatus { try await updates.change(.init(channel: .beta, macos: 27)) }
    func install(_ r: UpdateInstallRequest = .init(acceptLicense: true)) async throws -> (UpdateProgress, [UpdateProgress]) {
        let job = try await UpdateMethods.prepare(r, updates)
        var seen: [UpdateProgress] = []
        job.onPhase = { seen.append($0) }
        await job.work()
        return (job.state, seen)
    }
}

@Suite @MainActor struct UpdateRunTests {
    private func error(_ body: () async throws -> Any) async -> ViyError? { do { _ = try await body(); return nil } catch { return error as? ViyError } }
    private func ready(_ change: (UpdatingMac) -> Void = { _ in }) async throws -> UpdatingMac { let m = UpdatingMac(); _ = try await m.beta(); change(m); return m }

    @Test func theChannelIsSwitchedBothWaysAndAsked() async throws {
        let mac = UpdatingMac()
        // macOS still answers from the old channel at first.
        mac.slowScan = 2
        let s = try await mac.beta()
        #expect(s.channel.kind == .beta && s.channel.macos == 27 && s.offers?.map(\.version) == ["27.4"] && s.free == 60_000_000 * 1024 && mac.scans == 3)
        #expect(mac.values == [MacUpdates.audience: BetaChannel.all[3].audience, MacUpdates.catalog: BetaChannel.all[3].catalog])
        #expect(mac.commands.contains("-HUP mobileassetd") && mac.commands.contains("-HUP betaenrollmentd"))
        let back = try await mac.updates.change(.init(channel: .release))
        #expect(back.channel.kind == .release && back.offers == [] && mac.values.isEmpty)
        // Once more there is nothing to delete.
        #expect(try await mac.updates.change(.init(channel: .release)).channel.kind == .release)
    }

    @Test func whatCanNotBeKnownIsSaid() async throws {
        let mac = UpdatingMac()
        mac.offline = true
        let s = try await mac.beta()
        #expect(s.offers == nil && s.unknown?.contains("offline") == true && s.channel.kind == .beta)
        #expect(try await mac.updates.status(ask: false).unknown == "Apple was not asked")
        #expect(MacUpdates.free("df: no such file") == nil && MacUpdates.free("") == nil)
        #expect(await error { try await mac.updates.change(.init(channel: .own)) }?.code == .badRequest)
        #expect(await error { try await mac.updates.change(.init(channel: .release, macos: 27)) }?.code == .badRequest)
        mac.capabilities = []
        #expect(await error { try await mac.updates.status(ask: false) }?.code == .toolsOutdated)
    }

    @Test(arguments: [false, true]) func anUpdateGoesAllTheWay(agent: Bool) async throws {
        let mac = try await ready { $0.agentAsks = agent; $0.both = true; $0.lost = 1; $0.closes = true; $0.cover = 4 }
        let (p, seen) = try await mac.install()
        #expect(mac.cover == 0, "it was done before anybody could have clicked")
        #expect(p.phase == .done && p.to == mac.target && p.from.version == "26.4" && p.accessibility == true && p.note?.contains("Setup Assistant") == true && p.error == nil, "\(p.lines)")
        #expect(seen.map(\.phase) == [.downloading, .preparing, .restarting, .starting, .done], "\(seen.map(\.phase))")
        #expect(mac.typed == 2 && mac.logins == 0 && !mac.wrong, "typed \(mac.typed)")
    }

    @Test func inMacOS14TheWayGoesThroughALink() async throws {
        let mac = try await ready { $0.link = true; $0.misses = 1 }
        let p = try await mac.install().0
        #expect(p.phase == .done && mac.clicks == 2 && !mac.wrong, "\(p.lines)")
        // It does not click for ever.
        let dead = try await ready { $0.link = true; $0.misses = 99 }
        let f = try await dead.install().0
        #expect(f.phase == .failed && dead.clicks == 3 && f.error?.message.contains("shows no button that installs macOS 27.4 Beta") == true, "\(f.lines)")
    }

    @Test func thePasswordAtTheLoginWindowIsTypedOnce() async throws {
        let mac = try await ready { $0.asksAtLogin = true; $0.license = false }
        #expect(try await mac.install().0.phase == .done && mac.logins == 1)
    }

    @Test func aPersonInControlOnlyDelaysTheRestart() async throws {
        let mac = try await ready { $0.person = 2 }
        #expect(try await mac.install().0.phase == .done && mac.person == 0)
    }

    @Test func nothingBeginsWhenItCanNotEndWell() async throws {
        let mac = UpdatingMac()
        #expect(await error { try await mac.install(.init()) }?.hint?.contains("--accept-license") == true)
        #expect(await error { try await mac.install() }?.code == .updateNotOffered)
        _ = try await mac.beta()
        mac.savedPassword = false
        #expect(await error { try await mac.install() }?.code == .credentialNotFound); mac.savedPassword = true
        mac.disk = 10_000_000
        #expect(await error { try await mac.install() }?.message.contains("free in the VM") == true); mac.disk = 60_000_000
        mac.macSpace = 10_000_000_000
        #expect(await error { try await mac.install() }?.message.contains("the Mac's disk") == true); mac.macSpace = nil
        mac.accessibility = false
        #expect(await error { try await mac.install() }?.code == .accessibilityNotGranted); mac.accessibility = true
        mac.system = MacBuild(version: "12.6", build: "21G115")
        #expect(await error { try await mac.install() }?.message.contains("not known") == true)
        #expect(mac.step == .idle && mac.typed == 0)
    }

    @Test func aFailureTellsWhatIsThere() async throws {
        let gaveUp = try await ready { $0.givesUp = true }.install().0
        #expect(gaveUp.phase == .failed && gaveUp.error?.message.contains("still has macOS 26.4") == true && gaveUp.error?.message.contains("Upgrade Now") == true, "\(gaveUp.lines)")
        let noRoom = try await ready { $0.failure = "Unable to install macOS 27.4 Beta"; $0.lost = 1 }.install().0
        #expect(noRoom.error?.message.hasPrefix("macOS says: Unable to install") == true, "\(noRoom.lines)")
        let wrong = try await ready { $0.rightPassword = false }.install().0
        #expect(wrong.error?.message.contains("did not accept the password") == true, "\(wrong.lines)")
        let stuck = try await ready { $0.lost = 99 }.install().0
        let deaf = try await ready { $0.deaf = true }.install().0
        #expect(deaf.error?.message.contains("pressed 5 times") == true, "\(deaf.lines)")
        #expect(stuck.phase == .failed && stuck.error?.message.contains("did not begin") == true, "\(stuck.lines)")
    }

    @Test func aQuestionOfSomebodyElseIsLeftAlone() async throws {
        let mac = try await ready { $0.foreign = "Evil is trying to authenticate user." }
        let p = try await mac.install().0
        #expect(p.phase == .failed && p.error?.message.contains("Evil") == true && mac.typed == 0 && !mac.wrong, "\(p.lines)")
    }

    @Test func onlyTheButtonOfTheOfferIsPressed() {
        func text(_ s: String) -> ElementInfo { ElementInfo(ref: "t", depth: 1, role: "StaticText", value: .string(s)) }
        func button(_ s: String, _ ref: String, depth: Int = 1) -> ElementInfo { ElementInfo(ref: ref, depth: depth, role: "Button", name: s) }
        let offer = MacOffer(label: "", title: "macOS Tahoe 26.4", version: "26.4", beta: false), window = ElementInfo(ref: "w", depth: 0, role: "Window")
        func ref(_ all: [ElementInfo]) -> String? { UpdatePanel(ElementTree([window] + all), offer).button?.ref }
        #expect(ref([text("macOS Sequoia 15.7.3"), button("Update Now", "a"), text("Also available"), text("macOS Tahoe 26.4"), button("Upgrade Now", "b")]) == "b")
        #expect(ref([text("macOS Sequoia 15.7.3"), button("Update Now", "a")]) == nil)
        #expect(ref([button("Update Now", "a")]) == nil, "nothing tells what it installs")
        #expect(ref([text("macOS Tahoe 26.4.1"), button("Update Now", "a")]) == nil && ref([text("macOS Tahoe 26.4.0"), button("Update Now", "a")]) == "a")
        #expect(ref([text("macOS Tahoe 26.4"), ElementInfo(ref: "s", depth: 1, role: "Sheet"), button("Install Now", "c", depth: 2)]) == "c")
        // The progress of a scan is not that of a download.
        let bar = ElementInfo(ref: "p", depth: 1, role: "ProgressIndicator", value: .double(0.4))
        #expect(UpdatePanel(ElementTree([window, bar, text("Checking for updates…")]), offer).progress == nil)
        let going = UpdatePanel(ElementTree([window, bar, text("Downloading: 5 minutes remaining")]), offer).progress
        #expect(going?.percent == 40 && going?.note?.contains("5 minutes") == true)
    }

    @Test func whatDisturbsAnUpdateIsRefused() {
        let now = MacBuild(version: "26.4"), offer = MacOffer(label: "", title: "macOS 27.4 Beta", version: "27.4", beta: true)
        func refused(_ method: String, _ phase: UpdateProgress.Phase?, _ params: JSONValue = .object([:])) -> Bool {
            do { try UpdateMethods.refuse(Request(id: 1, method: method, params: params), phase.map { UpdateProgress(phase: $0, from: now, offer: offer) }); return false } catch { return (error as? ViyError)?.code == .updateRunning }
        }
        for m in ["vm.input", "vm.permission", "vm.update_channel", "vm.update_tools"] { #expect(refused(m, .downloading) && !refused(m, nil), "\(m)") }
        for m in ["vm.state", "vm.screenshot", "vm.exec", "vm.update_install", "vm.update_progress"] { #expect(!refused(m, .restarting), "\(m)") }
        #expect(refused("vm.stop", .restarting) && !refused("vm.stop", .downloading) && !refused("vm.stop", .restarting, .object(["force": .bool(true)])) && refused("vm.stop", .preparing, .object(["save": .bool(true)])))
    }
}
