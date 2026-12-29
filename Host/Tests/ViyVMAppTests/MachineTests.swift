import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyVMApp

@Suite struct MachineTests {
    private func machine(_ s: VMState, shown: Bool = false, busy: Bool = false) -> Machine { var m = Machine(name: "a", state: s); m.windowShown = shown; m.busy = busy; return m }

    @Test func mainActionFollowsTheState() {
        #expect(machine(.stopped).main == .start && machine(.failed).main == .details && machine(.stopping).main == .none)
        for s in [VMState.starting, .running, .guestReady] { #expect(machine(s).main == .show && machine(s, shown: true).main == .hide) }
    }

    @Test func filesAreTouchedOnlyWhenStill() {
        for s in [VMState.starting, .running, .guestReady, .stopping] { #expect(machine(s).runs && !machine(s).isStill) }
        #expect(machine(.stopped).isStill && machine(.failed).isStill && !machine(.starting).canStop && machine(.running).canStop)
    }

    @Test func stoppingAsksOnlyWhenWorkCouldBeLost() {
        #expect(machine(.guestReady, busy: true).asksBeforeStop && machine(.running).asksBeforeStop)
        #expect(!machine(.guestReady).asksBeforeStop)
    }

    @Test func aPausedMachineStillHasItsPlace() { Speech.test(in: .en) {
        let m = machine(.paused)
        #expect(m.main == .resume && m.runs && !m.isStill && m.canStop && m.asksBeforeStop && m.stateText == "Paused")
    } }

    @Test func aSavedMachineGoesOn() {
        #expect(machine(.saved).main == .start && machine(.saved).isStill && !machine(.saved).canStop && machine(.saving).runs && machine(.saving).main == .none)
        let m = Machine(VMSummary(name: "x", kind: "vm", state: "saved", savedAt: Date()))
        #expect(m.state == .saved && m.savedAt != nil)
    }

    @Test func networkIsToldInWords() {
        Speech.test(in: .en) {
        var m = machine(.guestReady), r = NetworkRules()
        #expect(m.networkText == nil && r.words == nil)
        m.network = r; #expect(m.networkText == "Network under control: no changes")
        let p = NetworkPreset.badWifi; r.delay = p.delay; r.loss = p.loss
        #expect(r.words == "Bad Wi-Fi" && NetworkPreset.of(r) == p)
        r.dns = [.init(name: "a.com", answer: .none)]; r.delay = 1; #expect(r.words == "Changed speed · rules: 1")
        r.offline = true; #expect(r.words == "No network")
        }
    }

    @Test func copyOptionsBecomeChoices() {
        var o = CopyOptions()
        #expect(o.identity(saved: false) == .automatic)
        o.ecid = .own; o.typed = " 0x7 "
        #expect(o.identity(saved: false) == .ecid(7))
        // The picker is off then, whatever was chosen before.
        #expect(o.identity(saved: true) == .automatic)
        o.typed = "zz"; #expect(o.identity(saved: false) == nil)
        o.state = false; #expect(o.identity(saved: true) == nil)
    }

    @Test func names() {
        #expect(Machine.freeName("vm", taken: []) == "vm" && Machine.freeName("vm", taken: ["VM", "vm-2"]) == "vm-3")
        #expect(Machine.problem("a b", taken: []) != nil && Speech.test(in: .en) { Machine.problem("Demo", taken: ["demo"]) } == "This name is taken." && Machine.problem("demo", taken: []) == nil && Machine.problem("", taken: []) == "")
    }

    @Test func aFolderThatCantBeReadIsShownAsFailed() {
        let m = Machine(VMSummary(name: "x", kind: "vm", state: "broken", error: ViyError(.badVM, "bad")))
        #expect(m.state == .failed && m.error != nil)
    }

    /// After a "Don't Allow" the window would say that there are no machines yet.
    @Test func aFolderThatMayNotBeReadIsNotEmpty() async throws {
        let home = Home(url: FileManager.default.temporaryDirectory.appending(path: "viy-closed-\(UUID().uuidString.prefix(8))"))
        try FileManager.default.createDirectory(at: home.url, withIntermediateDirectories: true)
        defer { chmod(home.url.path, 0o700); try? FileManager.default.removeItem(at: home.url) }
        let open = await Machines.read(home); #expect(open.closed == nil && open.missing == nil)
        chmod(home.url.path, 0)
        let shut = await Machines.read(home); #expect(shut.closed == home.url && shut.missing == nil)
        let gone = await Machines.read(Home(url: home.url.appending(path: "none"))); #expect(gone.missing != nil && gone.closed == nil)
    }

    @Test func theCommandSurvivesTheShell() {
        #expect(AgentSettings.command("/Applications/ViyVM.app/Contents/Helpers/viy") == "claude mcp add --scope user viy -- /Applications/ViyVM.app/Contents/Helpers/viy mcp")
        #expect(AgentSettings.command("/My Apps/it's/viy") == #"claude mcp add --scope user viy -- '/My Apps/it'\''s/viy' mcp"#)
    }

    @Test func buildWishesBecomeWords() {
        let usual = ["--cpus", "4", "--memory", "8", "--disk", "128"]
        var w = BuildWishes(); w.source = .release("13.6")
        #expect(w.arguments == ["--ipsw", "13.6"] + usual)
        w.identity = .ecid; #expect(w.ecidIsBad)
        w.ecid = "0x1122334455667788"; w.hardware.diskGB = 100; w.accessibility = true; w.license = true
        #expect(!w.ecidIsBad && w.arguments == ["--ipsw", "13.6", "--ecid", "0x1122334455667788", "--cpus", "4", "--memory", "8", "--disk", "100", "--accessibility", "--accept-license"])
        w = BuildWishes(); w.source = .file(URL(filePath: "/a b/mac.ipsw")); #expect(w.arguments == ["--ipsw", "/a b/mac.ipsw"] + usual)
        w = BuildWishes(); w.source = .latest; w.model = .v1; w.accessibility = true
        #expect(w.machineArguments == ["--ipsw", "latest", "--model", "v1"] + usual + ["--display", "1280x800"], "Accessibility only comes with the automatic setup")
        w.automatic = true; w.place = URL(filePath: "/Volumes/Work"); w.hardware.display = ScreenSize(1440, 900)
        #expect(w.machineArguments == ["--ipsw", "latest", "--model", "v1"] + usual + ["--accessibility", "--display", "1440x900", "--auto", "--folder", "/Volumes/Work"])
    }

    @MainActor @Test func aMachineInTheMakingCanOnlyBeLookedAt() {
        var b = BuildItem(name: "new", stage: .install, progress: 0.42, runs: true); b.machine = true
        let m = Machine(b), d = Desk(Machines(list: [m], images: [], builds: [b]))
        #expect(m.id == "new" && !m.isStill && !m.runs && m.stateText == "Installing macOS, 42%")
        #expect(Desk.Action.allCases.filter { d.can($0, m) } == [.info] && d.machines.taken == 1)
        b.runs = false; #expect(Machine(b).stateText == "Not finished")
        var fresh = machine(.stopped); fresh.needsSetup = true
        #expect(fresh.stateText == "Needs setup" && Desk.title(.start, fresh) == "Start Setup")
    }

    @MainActor @Test func onlyARunningBuildRulesItsMachine() {
        let m = Machines(list: [], images: [], builds: [BuildItem(name: "a", stage: .tools, runs: true), BuildItem(name: "b", stage: .tools, runs: false)])
        #expect(m.isBuilding("build-a") && !m.isBuilding("build-b") && !m.isBuilding("a"))
    }

    @Test @MainActor func actionsFollowTheState() {
        let on = machine(.guestReady), off = machine(.stopped); var saved = machine(.saved); saved.savedAt = .now
        func can(_ m: Machine, others: [Machine] = [], builds: [BuildItem] = []) -> Set<Desk.Action> {
            let d = Desk(Machines(list: [m] + others, images: [], builds: builds)); return Set(Desk.Action.allCases.filter { d.can($0, m) })
        }
        #expect(can(on) == [.show, .pause, .stop, .save, .info, .configure, .network, .rules, .tools, .update, .events])
        #expect(can(machine(.paused)) == [.show, .resume, .stop, .save, .info, .configure, .network, .rules, .events])
        var updating = machine(.running); #expect(!can(updating).contains(.update)); updating.updating = true
        #expect(can(updating).contains(.update) && Speech.test(in: .en) { updating.stateText } == "Updating macOS…")
        #expect(can(off) == [.start, .info, .configure, .network, .rules, .tools, .copy, .move, .makeImage, .delete])
        #expect(can(saved) == [.start, .startFresh, .info, .configure, .network, .rules, .copy, .move, .makeImage, .delete])
        let busy = ["b", "c"].map { Machine(name: $0, state: .running) }
        #expect(can(off, others: busy) == [.info, .configure, .network, .rules, .copy, .move, .makeImage, .delete], "both places are taken")
        #expect(can(off, others: [busy[0]], builds: [BuildItem(name: "x", stage: .install, runs: true)]) == [.info, .configure, .network, .rules, .copy, .move, .makeImage, .delete], "installing takes a place")
        #expect(can(off, others: [busy[0]], builds: [BuildItem(name: "x", stage: .ipsw, runs: true)]).contains(.start), "downloading does not")
        let own = Machine(name: "build-x", state: .running)
        #expect(can(own, builds: [BuildItem(name: "x", stage: .tools, runs: true)]) == [.info], "the machine of a build")
        #expect(Set(Desk.groups.flatMap { $0 }) == Set(Desk.Action.allCases))
    }

    @Test @MainActor func dangerousActionsAsk() {
        let d = Desk(Machines(list: [machine(.stopped)], images: [])), m = d.machines.list[0]
        d.act(.delete, m); #expect(d.deleting == m)
        d.act(.tools, m); #expect(d.tools == m)
        d.act(.stop, m); #expect(d.stopping == nil, "it does not run")
        d.act(.network, m); #expect(d.network == "a" && d.sheet == nil, "a window of its own, also for a machine that is off")
        let r = Desk(Machines(list: [machine(.running)], images: [])); r.act(.stop, r.machines.list[0]); #expect(r.stopping != nil)
    }

    @Test func screensAndHardwareAreChecked() throws {
        #expect(try ScreenSize(parsing: "1440x900") == ScreenSize(1440, 900) && ScreenSize(parsing: "1920 × 1080") == ScreenSize(1920, 1080))
        for bad in ["", "1440", "10x10", "axb", "1x2x3", "99999x900"] { #expect(throws: ViyError.self) { try ScreenSize(parsing: bad) } }
        var n = NewVM(); try n.check(); n.cpus = 1000; #expect(throws: ViyError.self) { try n.check() }; #expect(n.fitted.cpus == NewVM.cpuLimit)
        #expect(HardwareFields.steps([4, 8, 16], 10, upTo: 8) == [4, 8, 10])
    }

    @Test @MainActor func aMachineThatCantBeUsedOnlyTellsWhy() {
        let good = Machine(name: "a", state: .stopped)
        let away = Machine(VMSummary(name: "b", kind: "vm", state: VMSummary.away, folder: "/Volumes/X", error: ViyError(.vmNotFound, "gone")))
        let twice = Machine(VMSummary(name: "a", kind: "vm", state: VMSummary.nameTaken, folder: "/Volumes/Y", error: ViyError(.vmExists, "twice")))
        #expect(away.trouble == .away && twice.trouble == .nameTaken && twice.main == .details && !twice.isStill && !twice.runs)
        #expect(Set([good, away, twice].map(\.id)).count == 3)
        let desk = Desk(Machines(list: [good, twice, away], images: []))
        #expect(Desk.Action.allCases.filter { desk.can($0, twice) } == [.info] && Desk.Action.allCases.filter { desk.can($0, away) } == [.info])
        #expect(desk.can(.move, good) && desk.machine(twice.id) == twice && desk.machine("a") == good)
        let moving = Desk(Machines(list: [good], images: [], transfer: Transfer(name: "a", source: "a", moving: true)))
        #expect(!moving.can(.start, good) && !moving.can(.delete, good))
    }
}
