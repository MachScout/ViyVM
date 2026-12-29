import AppKit
import Virtualization
import ViyCore
import ViyProtocol

func log(_ text: String) {
    // The older `write(_:)` ends the process when the disk with the log is gone.
    try? FileHandle.standardError.write(contentsOf: Data("\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) \(text)\n".utf8))
}

/// One virtual machine with its window, screen and input.
public struct StartOptions: Sendable {
    /// Raw disk images to attach read-only.
    public var readOnlyDisks: [URL]
    public var firstBootAccount: FirstBootAccount?
    public var showWindow: Bool
    /// Forget the saved state and boot.
    public var fresh: Bool
    /// Take the network through this process, for rules and a log.
    public var network: Bool
    /// Folders for this run only, beside those in the settings.
    public var shares: [SharedFolder] = []
    /// Start macOS Recovery instead of macOS.
    public var recovery: Bool
    public init(readOnlyDisks: [URL] = [], firstBootAccount: FirstBootAccount? = nil, showWindow: Bool = false, fresh: Bool = false, network: Bool = false, shares: [SharedFolder] = [], recovery: Bool = false) {
        self.shares = shares
        self.fresh = fresh; self.network = network; self.recovery = recovery
        self.readOnlyDisks = readOnlyDisks; self.firstBootAccount = firstBootAccount; self.showWindow = showWindow
    }
}

/// The user that a freshly installed macOS 27 creates at its first start, instead of showing Setup Assistant.
public struct FirstBootAccount: Decodable, Sendable {
    var user, password: String
    var fullName: String?

    /// From a JSON file, so that the password is never on a command line.
    public init(file: URL) throws {
        do { self = try JSONDecoder().decode(Self.self, from: FileHandle(forReadingFrom: file).readToEnd() ?? Data()) } catch {
            throw ViyError(.badRequest, "Can't read the account from \(file.path).", hint: #"It has to be JSON: {"user": "…", "password": "…", "fullName": "…"}"#)
        }
    }

    func apply(to options: VZMacOSVirtualMachineStartOptions) throws {
        guard #available(macOS 27, *) else { throw ViyError(.badRequest, "Creating the account at the first start needs macOS 27 on this Mac.", hint: "Go through Setup Assistant in the VM instead.") }
        let p = VZMacGuestProvisioningOptions()
        p.username = user; p.password = password; p.fullName = fullName ?? user
        p.logsInAutomatically = true; p.enablesRemoteLogin = false
        do { try options.setGuestProvisioning(p) } catch { throw ViyError(.badRequest, "macOS does not accept the account: \(error.localizedDescription)") }
    }
}

@MainActor final class VMHost: NSObject, VZVirtualMachineDelegate {
    private(set) var bundle: VMBundle
    let width, height: Int
    /// Pixels for each point, both ways.
    private let density: Int
    private let power = Power()
    private(set) var state: VMState { get { power.state } set { power.state = newValue } }
    /// Called with nil after the guest shut down, or with why the VM ended.
    var onEnd: (ViyError?) -> Void = { _ in }
    var onState: (VMState) -> Void = { _ in }

    private let vm: VZVirtualMachine
    private let configuration: VZVirtualMachineConfiguration
    private let extraDisks, extraShares: Bool
    private let addresses: AddressFinder
    let screenWindow: ScreenWindow
    private(set) var control = Control()
    private var agentActed = ContinuousClock.now
    private let screen: ScreenCapture
    private let input: ViewInput
    private let queue = ActionQueue()
    let events = EventLog()
    let credentials = Credentials.store()
    /// Whether the guest tools are asked for the focus before each key of an account value. There is no setting for it yet.
    var checksFields = true
    let redactor = Redactor()
    /// Set by `Runner`; there is none in unit tests.
    var journal: RunnerJournal?
    /// The same.
    var policy: PolicyDesk?
    /// The user of the VM has several names; a rule for any of them is meant for all.
    func accountNames(_ name: String) -> [String] { MacAccount.all(name, vm: bundle.name, bundle.meta) }
    let transfers = TransferHub()
    let observers = Observers()
    private(set) var recorder: Recorder?
    let guest: GuestHub
    /// Nil without network control.
    let network: NetworkControl?
    private let oldNames: OldNames

    init(_ bundle: VMBundle, options: StartOptions = .init()) throws {
        let readOnlyDisks = options.readOnlyDisks
        self.bundle = bundle
        (width, height) = bundle.config.display
        density = bundle.meta.extras?.retina == true ? 2 : 1
        if options.network, bundle.meta.extras?.network == .off { throw ViyError(.badRequest, "The network of \"\(bundle.name)\" is switched off in its settings.", hint: "Switch it on: viy set \(bundle.name) --network usual") }
        guest = GuestHub(log: events, proven: bundle.meta.provenTools == true)
        let saved = SavedState(bundle).exists && !options.fresh, kept = saved ? bundle.meta.network : nil
        if saved, kept == nil, options.network {
            throw ViyError(.badRequest, "\"\(bundle.name)\" was saved without network control, and goes on only with the network it had.", hint: "Start it, shut it down, and start it with --net; or forget the state with --fresh.")
        }
        oldNames = OldNames(guest)
        network = options.network || kept != nil || !saved && bundle.meta.extras?.network == .control ? try NetworkControl(rules: kept ?? NetworkRules(), guest: guest) : nil
        configuration = try bundle.configuration(readOnlyDisks: readOnlyDisks, network: network?.attachment, shares: options.shares)
        extraDisks = !readOnlyDisks.isEmpty; extraShares = !options.shares.isEmpty
        addresses = AddressFinder(guest: guest, mac: bundle.config.macAddress)
        vm = VZVirtualMachine(configuration: configuration)
        let view = GuestView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.virtualMachine = vm
        screenWindow = ScreenWindow(name: bundle.name, view: view, width: width, height: height)
        let window = screenWindow.window
        let spare = WindowScreenSource(window: window, view: view, width: width, height: height)
        // For checking the spare source, which otherwise only works when the first one fails.
        let onlySpare = ProcessInfo.processInfo.environment["VIY_SCREEN_SOURCE"] == spare.name
        screen = ScreenCapture(main: onlySpare ? spare : LayerScreenSource(view: view), spare: spare)
        input = ViewInput(view: view, window: window, width: width, height: height)
        super.init()
        vm.delegate = self
        power.onChange = { [weak self] in log("state \($0.rawValue)"); self?.onState($0); self?.screenWindow.update() }
        power.machine = .init(pause: { [weak self] in try await self?.holdMachine() }, resume: { [weak self] in try await self?.letMachineGoOn() })
        queue.mayBegin = { [weak self] in if self?.state == .paused { throw Paused.refusal } }
        guest.onChange = { [weak self] in self?.guestChanged() }
        guest.onProven = { [weak self] in self?.bundle.meta.provenTools = true; self?.keepMeta() }
        input.mayAct = { [weak self] in Control.trusted || self?.control.held != true }
        screenWindow.attach(self)
    }

    /// Set until the guest tools call: then somebody has restarted the VM into macOS.
    private(set) var inRecovery = false
    /// macOS Recovery has drawn its first screen.
    var onRecovery: () -> Void = {}
    static let recoveryRefusal = ViyError(.guestNotConnected, "This VM is in macOS Recovery, where there are no guest tools.",
                                          hint: "Pictures, input by coordinates and waits for a text work there. To get back to macOS stop the VM and start it again.")

    private func watchRecovery() async {
        let began = ContinuousClock.now
        let there = await RecoveryScreen.appears(runs: { [self] in state == .running }, over: { [self] in ended || !inRecovery || began.duration(to: .now) > .seconds(300) }) { [self] in try? await texts(in: nil).map(\.text) }
        if there { log("macOS Recovery shows its screen"); onRecovery() }
    }

    func start(_ options: StartOptions = .init()) async throws {
        let saved = SavedState(bundle)
        if options.recovery {
            guard options.firstBootAccount == nil else { throw ViyError(.badRequest, "macOS Recovery creates no account.", hint: "Start macOS first, without --recovery.") }
            guard !saved.exists || options.fresh else {
                throw ViyError(.badRequest, "\"\(bundle.name)\" has a saved state, and macOS Recovery can't start beside it.", hint: "Start it, shut it down, and start it with --recovery; or forget the state with --fresh.")
            }
        }
        saved.clean()
        do {
            if saved.exists, !options.fresh {
                guard !extraDisks, options.firstBootAccount == nil else {
                    throw ViyError(.badRequest, "\"\(bundle.name)\" has a saved state, which goes on only with the devices it had.", hint: "Start it without the extra disk, or with --fresh to forget the state.")
                }
                guard !extraShares else {
                    throw ViyError(.badRequest, "\"\(bundle.name)\" has a saved state, which goes on only with the shared folders it had.", hint: "Start it without --share, or with --fresh to forget the state.")
                }
                try await whenThereIsRoom { try await saved.resume(vm) }
                log("resumed the saved state")
                clockIsLate = true; networkIsLate = true; addresses.confirmed = false
            } else {
                let o = VZMacOSVirtualMachineStartOptions()
                if let account = options.firstBootAccount { try account.apply(to: o) }
                o.startUpFromMacOSRecovery = options.recovery; inRecovery = options.recovery
                try await whenThereIsRoom { try await saved.forget { try await vm.start(options: o) } }
            }
        } catch let e as ViyError { throw e } catch let e as VZError where e.code == .virtualMachineLimitExceeded {
            throw ViyError(.vmLimit, "macOS runs at most two macOS VMs at a time.", hint: "Stop one: viy list, viy stop <vm>")
        } catch { throw ViyError(.vmFailed, "The VM did not start: \(error.localizedDescription)") }
        if bundle.meta.network != nil || options.fresh { bundle.meta.network = nil; keepMeta() }
        if let device = vm.socketDevices.first as? VZVirtioSocketDevice { guest.listen(on: device); transfers.listen(on: device) }
        state = .running
        Task { await watchPictures() }
        if inRecovery { Task { await watchRecovery() } }
    }

    /// Once macOS refused a VM right after it had been saved, with only one other running; it did not happen again in 20
    /// tries. So when no two others run, the refusal is not taken for the last word.
    private func whenThereIsRoom(_ run: () async throws -> Void) async throws {
        // After a save with another VM running the place was free only 8 seconds later.
        let end = ContinuousClock.now + .seconds(20)
        while true {
            do { return try await run() } catch let e as VZError where e.code == .virtualMachineLimitExceeded {
                let home = Home.current(), others = home.names(.vms).filter { n in n != bundle.name && (try? home.bundleURL(.vms, n)).map(VMLock.isHeld) == true }
                guard others.count < 2, .now < end else { throw e }
                log("macOS says that two VMs run, but there are fewer; trying again")
                try await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    /// Switches the VM off when the tests that made it have ended without doing so.
    func watchOwner(_ owner: ProcessMark) -> Task<Void, Never> {
        Task { [weak self] in
            while owner.isAlive { try? await Task.sleep(for: .seconds(1)); if Task.isCancelled { return } }
            log("the tests that made this VM are gone: switching it off")
            // A state that is being saved is meant to stay.
            while let self, !ended { if state != .saving { try? await stop(force: true) }; try? await Task.sleep(for: .milliseconds(500)) }
        }
    }

    private func keepMeta() { do { try bundle.save() } catch { log("viy.json was not saved: \(error)") } }

    func changeNetwork(_ c: NetworkChange) async throws -> NetworkStatus {
        guard let network else { throw NetworkControl.off }
        let before = network.rules, s = try network.set(c)
        if s.rules != before { events.append(GuestEvent(.networkChanged, source: .host, details: s.rules.summary)); log("network: \(s.rules.summary)"); screenWindow.update() }
        await oldNames.rulesChanged()
        return s
    }

    /// Set while the guest does not know that it was paused.
    private var clockIsLate = false, clockSet: Task<Void, Never>?
    private func setClock() {
        guard clockIsLate, let root = guest.parts[.root] else { return }
        clockIsLate = false
        clockSet = Task {
            // A fraction of a second for the way does not matter.
            do {
                let a: ClockAnswer = try await root.call("clock.set", JSONValue(encoding: ClockRequest(time: Date().timeIntervalSince1970))).decode()
                log("the guest's clock was late by \(String(format: "%.1f", a.late)) s")
            } catch { log("the guest's clock was not set, and may be late until macOS there sets it: \(error)") }
        }
    }

    /// Set until the network of a VM that went on has been waited for. Each part of the guest tools that calls in asks for it.
    private var networkIsLate = false, networkWait: Task<Void, Never>?
    private func networkBack() async {
        guard networkIsLate, bundle.meta.extras?.network != .off, NetworkBack.canCome(network?.rules) else { return }
        let task = networkWait ?? Task {
            let began = ContinuousClock.now
            do {
                let there = try await NetworkBack(guest: guest).wait(), took = String(format: "%.1f", (ContinuousClock.now - began) / .seconds(1))
                if there { addresses.confirmed = true }
                log(there ? "the network of the guest was there after \(took) s" : "the guest has no network \(took) s after it went on; not waiting for it any longer")
            } catch { log("nobody could tell whether the guest has a network again: \(error)") }
            networkIsLate = false
        }
        networkWait = task
        await task.value
    }

    /// The address in the network of the VMs on this Mac.
    func address() async throws -> VMAddress {
        guard bundle.meta.extras?.network != .off else { throw ViyError(.badRequest, "The network of \"\(bundle.name)\" is switched off in its settings, so it has no address.", hint: "Switch it on: viy set \(bundle.name) --network usual") }
        return try await addresses.find()
    }

    /// The daemon that knows the right time already.
    private weak var toldTime: GuestConnection?

    private func guestChanged() {
        if inRecovery, !guest.parts.isEmpty { inRecovery = false; log("macOS runs again instead of its Recovery") }
        guard state == .running || state == .guestReady else { return }
        setClock()
        network?.nameApplications()
        if let root = guest.parts[.root] { learnTools(root); finishGrowth(root); if root !== toldTime { toldTime = root; ConditionMethods.connected(root) } }
        guard let session = guest.parts[.session] else { state = .running; return }
        if let os = session.hello.os, bundle.meta.os != os || bundle.meta.toolsVersion != session.hello.version {
            bundle.meta.os = os; bundle.meta.toolsVersion = session.hello.version
            keepMeta()
        }
        // The other part may call in while this one is looked at.
        guard state == .running, readying !== session else { return }
        readying = session
        Task {
            await inputArrives(session)
            await desktop(session)
            await networkBack()
            if readying === session { readying = nil }
            if guest.parts[.session] === session, state == .running { state = .guestReady }
        }
    }
    private weak var readying: GuestConnection?

    private func learnTools(_ root: GuestConnection) {
        let can = root.hello.capabilities.map(\.rawValue).sorted()
        if bundle.meta.toolsCan != can || bundle.meta.needsSetup != nil { bundle.meta.toolsCan = can; bundle.meta.needsSetup = nil; keepMeta() }
    }

    private var growing = false
    /// Lets macOS there take the space of a disk that has grown. If it can't, this start is given up and the old disk comes back.
    private func finishGrowth(_ root: GuestConnection) {
        guard let g = bundle.meta.growth, !growing else { return }
        growing = true
        Task {
            var why = "the guest tools are too old"
            if root.hello.capabilities.contains(.growDisk) {
                for attempt in 1...3 {
                    do {
                        let a: DiskGrowAnswer = try await guest.call(.root, "disk.grow", timeout: 240).decode()
                        guard a.container + 1_100_000_000 >= a.partition, a.partition > g.from - 1_000_000_000 else { throw ViyError(.internalError, "the system volume still has \(a.container / 1_000_000_000) GB") }
                        log("the disk has grown to \(g.to / 1_000_000_000) GB, and macOS there uses \(a.container / 1_000_000_000) GB of it")
                        try bundle.endGrowth(kept: true)
                        return
                    } catch {
                        why = (error as? ViyError)?.message ?? "\(error)"; log("the disk did not grow, attempt \(attempt): \(why)")
                        if ended { return }
                        try? await Task.sleep(for: .seconds(3))
                    }
                }
            }
            // A copy has no old disk to go back to; it only has some unused space.
            guard FileManager.default.fileExists(atPath: bundle.oldDisk.path) else { bundle.meta.growth = nil; keepMeta(); return }
            try? await vm.stop()
            do { try bundle.endGrowth(kept: false) } catch { log("\(error)") }
            end(ViyError(.vmFailed, "macOS in \"\(bundle.name)\" could not take the new space, so the old disk was put back: \(why)", hint: "Start it again; its disk is as before"))
        }
    }

    private var inputLost = false
    /// Nothing else would tell that clicks don't come through.
    private func inputArrives(_ session: GuestConnection) async {
        // As one job: whoever clicks meanwhile has their turn after it, and the mouse stays where they put it.
        let answer = (try? await inOrder { [self] in
            await InputCheck(session: session, guest: guest) { [self] x, y in try await press([.mouse(.move, x: x, y: y, clicks: 0, flags: 0)]) }.run()
        }) ?? .unknown
        inputLost = false
        switch answer {
        case .arrives, .unknown: break
        case .repaired: log("the mouse did not reach the guest, so the service of macOS there that takes it was started anew; now it does")
        case .lost(let refused):
            inputLost = true
            log("the mouse does not reach the guest, " + (refused.map { "and the service of macOS there that takes it could not be started anew: \($0)" } ?? "also after the service of macOS there that takes it was started anew"))
        }
    }

    /// Until the desktop can be used: for at most 60 s while the login goes on, and 20 s after that.
    private func desktop(_ session: GuestConnection) async {
        let began = ContinuousClock.now, needed = FirstClick.needed(session.hello.os)
        var clicked = false, end = began + .seconds(20)
        while .now < end, guest.parts[.session] === session {
            if let list: WindowList = try? await session.call("windows.list", timeout: 3).decode() {
                // The menu bar is in no window of macOS 27, so only its text tells.
                let bar = clicked ? (try? await texts(in: Rect(x: 0, y: 0, width: Double(width) / 2, height: 30))) ?? [] : []
                switch FirstClick.step(list, needed: needed, menuBar: bar.contains { $0.text.contains("Finder") || $0.text.contains("File") }, clicked: clicked, width: Double(width), height: Double(height)) {
                case .done: return
                case .covered: end = min(.now + .seconds(20), began + .seconds(60))
                case .wait: break
                case .click(let x, let y):
                    log("first click after the login"); clicked = true
                    _ = try? await perform([.click(x: x, y: y), .wait(ms: 500)])
                }
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// `brief` leaves out what only the guest knows, so it never waits. `all` adds windows that are not on the screen.
    func status(brief: Bool, all: Bool, address: Bool = false) async -> VMStatus {
        var s = VMStatus(name: bundle.name, state: state, display: Rect(x: 0, y: 0, width: Double(width), height: Double(height)), screenSource: screen.active)
        s.frozen = pictureAge
        s.personInControl = control.held; s.windowShown = screenWindow.shown; s.idle = idle; s.recording = recorder?.info; s.network = network?.rules; s.updating = UpdateMethods.running?.line
        for (role, c) in guest.parts { s.guest[role.rawValue] = GuestPart(c.hello, proven: c.proven) }
        if inputLost { s.inputLost = true }
        if inRecovery { s.recovery = true }
        if state == .paused { s.unavailable["windows"] = ViyError.Code.vmPaused.rawValue; return s }
        if brief { return s }
        async let found = address ? addressOrWhy() : nil
        s.loggedIn = await guest.loggedIn()
        do {
            let list: WindowList = try await guest.call(.session, "windows.list", JSONValue(encoding: WindowsRequest(all: all)), timeout: all ? 8 : 3).decode()
            s.windows = list.windows; s.activeApp = list.activeApp; s.accessibility = list.accessibility; s.apps = list.apps
            // Images made of this VM know it then: viy doctor tells which ones are without.
            if bundle.meta.accessibility != list.accessibility { bundle.meta.accessibility = list.accessibility; keepMeta() }
            if !list.accessibility { s.unavailable["title"] = ViyError.Code.accessibilityNotGranted.rawValue }
        } catch { s.unavailable["windows"] = (error as? ViyError)?.code.rawValue ?? ViyError.Code.internalError.rawValue }
        switch await found {
        case .success(let a): s.ip = a.ip; s.ipSource = a.source
        case .failure(let e): s.unavailable["ip"] = e.code.rawValue
        case nil: break
        }
        return s
    }
    private func addressOrWhy() async -> Result<VMAddress, ViyError>? {
        // Switched off it has none, which is nothing unknown.
        guard bundle.meta.extras?.network != .off else { return nil }
        do { return .success(try await address()) } catch { return .failure(error as? ViyError ?? ViyError(.internalError, "\(error)")) }
    }

    func status(brief: Bool = false) async -> VMStatus { await status(brief: brief, all: false) }

    // MARK: Screen and input

    func screenshot(_ request: ScreenshotRequest) async throws -> (info: ScreenshotInfo, png: Data) {
        let layout = try ScreenshotLayout(request, screenWidth: width, screenHeight: height, density: density)
        let frame = try await pixels()
        let png = try await Task.detached { try layout.png(frame) }.value
        let r = layout.region
        return (ScreenshotInfo(stream: 0, width: layout.width, height: layout.height, region: Rect(x: r.minX, y: r.minY, width: r.width, height: r.height),
                               scale: layout.scale, source: screen.active ?? "", frozen: pictureAge), png)
    }

    /// Why the last recording ended before anyone stopped it.
    private var recordingFailure: (any Error)?

    func startRecording(_ r: RecordingRequest) async throws -> RecordingInfo {
        guard recorder == nil else { throw ViyError(.badRequest, "The screen is being recorded already, into \(recorder!.url.path).", hint: "Stop that recording first.") }
        guard state == .starting || state == .running || state == .guestReady else { throw ViyError(.vmNotRunning, "The VM is not running.") }
        let url = try Recorder.file(r, vm: bundle.name, home: Home.current().url)
        let made = try Recorder(url, width: width, height: height, fps: r.fps ?? Recorder.defaultFPS, maxSeconds: r.maxSeconds ?? Recorder.defaultLimit)
        recorder = made; recordingFailure = nil
        made.start({ [screen, density] in await screen.picture().map { density == 1 ? $0 : $0.transformed(by: CGAffineTransform(scaleX: 1 / Double(density), y: 1 / Double(density)), highQualityDownsample: true) } }, began: { [weak self] in
            // The film begins here, and its events are counted from here.
            self?.events.append(GuestEvent(.recordingStarted, source: .host, details: url.path)); log("recording into \(url.path)")
        }, over: { [weak self] in
            Task {
                // Nobody waits for this one, so whoever stops the recording later is told.
                do { _ = try await self?.stopRecording() } catch { log("recording failed: \(error)"); self?.recordingFailure = error }
            }
        })
        screenWindow.update()
        // After its start a VM shows nothing for 10 to 25 seconds; nobody has to wait for that.
        if await !made.begun(within: 2) {
            if made.failed { if recorder === made { recorder = nil; screenWindow.update() }; return try await made.finish() }
            log("the recording waits for the first picture")
        }
        return made.info
    }

    func stopRecording() async throws -> RecordingInfo {
        guard let r = recorder else {
            defer { recordingFailure = nil }
            throw recordingFailure ?? ViyError(.badRequest, "The screen is not being recorded.")
        }
        defer {
            if recorder === r {
                recorder = nil
                // What never began has no end either.
                if r.hasBegun { events.append(GuestEvent(.recordingStopped, source: .host, details: r.url.path)) }
                log(r.hasBegun ? "recording ended" : "recording ended without a picture"); screenWindow.update()
            }
        }
        return try await r.finish()
    }

    /// The screen with one pixel for a point.
    func fullFrame() async throws -> CGImage {
        let frame = try await pixels()
        return density == 1 ? frame : try ScreenshotLayout(.init(), screenWidth: width, screenHeight: height, density: density).picture(frame)
    }

    func pixels() async throws -> CGImage {
        let width = width * density, height = height * density
        let frame = try await screen.frame()
        // While the guest changes its display mode the surface can have another size, and coordinates would lie.
        guard frame.width == width, frame.height == height else {
            throw ViyError(.captureFailed, "The guest's screen is \(frame.width)×\(frame.height), expected \(width)×\(height).", hint: "Try again in a few seconds.")
        }
        return frame
    }

    /// Runs a job after the input that came before it.
    func inOrder<T: Sendable>(_ job: @escaping @MainActor () async throws -> T) async throws -> T { try await queue.run(job) }

    /// Keys for a job that has its turn already.
    func press(_ steps: [InputStep]) async throws { try await input.perform(steps) }

    /// Where typed text would go. On the login screen only the daemon is there to tell.
    func focus(_ ref: String?, page: Bool = false) async throws -> FocusInfo {
        if guest.parts[.session] != nil { return try await guest.call(.session, "focus.get", JSONValue(encoding: FocusRequest(ref: ref, page: page ? true : nil)), timeout: 3).decode() }
        let f: FocusInfo = try await guest.call(.root, "focus.get", timeout: 3).decode()
        guard f.loginScreen else { throw GuestConnection.gone }
        return f
    }

    private var lastKeyboard: Keyboard?
    /// The one of the US without guest tools, with older ones, and at the login window: nobody there can tell then.
    func keyboard() async -> Keyboard {
        guard let session = guest.parts[.session], session.hello.capabilities.contains(.keyboard) else { return .us }
        do {
            var l: KeyboardLayout = try await session.call("keyboard.get", JSONValue(encoding: KeyboardRequest(known: lastKeyboard?.layout)), timeout: 1).decode()
            if l.keys == nil, l.id == lastKeyboard?.layout { lastKeyboard?.method = l.method.map { String($0.prefix(80)) }; return lastKeyboard! }
            if l.keys == nil { l = try await session.call("keyboard.get", JSONValue(encoding: KeyboardRequest()), timeout: 1).decode() }
            guard let k = Keyboard(l) else { throw ViyError(.internalError, "a layout without keys") }
            lastKeyboard = k
            return k
        } catch { log("the keyboard layout was not told: \(error)"); return .doubtful }
    }

    @discardableResult
    func perform(_ actions: [InputAction]) async throws -> InputResult {
        let plan = InputPlan(width: width, height: height, naturalScrolling: guest.parts[.session]?.hello.naturalScrolling ?? bundle.meta.naturalScrolling ?? true)
        // Before the first key: whatever comes back from the VM later may have it.
        redactor.learn(actions)
        return try await InputRun(plan: plan, source: self, send: { [input] in try await input.perform($0) }, hits: HitLog.current).run(actions, in: queue)
    }

    /// For the time while an action waits for its element.
    func mustAct() throws { if !input.mayAct() { throw Control.refusal } }

    func smallPicture(_ columns: Int, _ rows: Int) async -> [UInt8]? { await screen.cells(columns, rows) }

    // MARK: A picture that stands still

    private var pictures = PictureWatch(), frozen: FrozenPicture?, timesFrozen = 0, lookingHere: Task<Void, Never>?
    /// It stands still while this Mac sleeps, as the VM does.
    private let began = SuspendingClock.now
    private var running: Double { began.duration(to: .now) / .seconds(1) - rested }
    /// Seconds for which the VM was paused, and how often. A question to the guest that a pause has met says nothing.
    private var rested = 0.0, rests = 0
    /// Seconds since the last new picture, if it stands still.
    private var pictureAge: Double? { pictures.age(at: running).map { ($0 * 10).rounded() / 10 } }

    /// Sees whether new pictures of the screen come, as long as the VM runs.
    private func watchPictures() async {
        while !ended {
            // A paused VM draws nothing, and its time stands still too.
            guard state != .paused else { try? await Task.sleep(for: .milliseconds(200)); continue }
            switch pictures.look(screen.mark, at: running, mayAsk: state == .guestReady) {
            case .none: break
            case .ask:
                let session = guest.parts[.session], n = rests
                Task { let a = await session?.draw() ?? .unknown; pictures.hear(n == rests ? a : .unknown, at: running) }
            case .stopped(let silent): pictureStopped(silent: silent)
            case .movesAgain(let after):
                let line = "a new picture of the screen came after \(String(format: "%.1f", after)) s"
                log(line); frozen?.note(line); frozen = nil
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        frozen?.note("the VM ended before a new picture came")
    }

    private func pictureStopped(silent: Bool) {
        let line = "the picture of the screen has stood still for \(String(format: "%.1f", pictures.age(at: running) ?? 0)) s, " + (silent ? "and the guest tools in the session of the user do not answer" : "although macOS there has drawn since")
        timesFrozen += 1
        // Looking for the cause is work for this Mac, and that must not become a cause itself.
        guard timesFrozen <= FrozenPictures.kept else { return log(line) }
        do {
            let f = try FrozenPicture(bundle)
            frozen = f
            log("\(line); what may tell why goes into \(f.folder.path)")
            f.note(line)
            f.note("viy \(viyVersion) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString); in the VM macOS \(bundle.meta.os ?? "?") with guest tools \(bundle.meta.toolsVersion ?? "?")")
            f.note("this Mac is \(MacScreen.isLocked ? "locked" : "not locked"), its display is \(CGDisplayIsAsleep(CGMainDisplayID()) != 0 ? "off" : "on"); the window of the VM is \(screenWindow.shown ? "shown" : "hidden")")
            f.note("the picture lies in \(screen.mark.map { "surface \($0.surface), seed \($0.seed)" } ?? "no surface")")
            Task { do { f.add("screen.png", try await screenshot(.init()).png) } catch { f.note("no picture: \(error)") } }
            lookingHere = Task { await f.lookHere() }
            Task { await f.lookThere(guest) }
        } catch { log("\(line); nothing is kept about it: \(error)") }
    }

    /// Whoever stops or saves a VM because its picture stands still would take away what may tell why.
    private func finishLooking() async { if let lookingHere { try? await withTimeout(seconds: 10) { await lookingHere.value } } }

    // MARK: Who controls

    /// Called before anything a client does in the VM.
    func agentActs() throws {
        guard !control.held else { control.refuse(); screenWindow.update(); throw Control.refusal }
        agentActed = .now
    }

    /// Seconds since a client did something in the VM.
    var idle: Double { agentActed.duration(to: .now) / .seconds(1) }

    func takeControl() {
        guard !control.held, state == .running || state == .guestReady else { return }
        control.take()
        input.letGo()
        events.append(GuestEvent(.controlTaken, source: .host)); log("a person took control"); journal?.person("control.taken")
        controlChanged()
    }

    /// Whoever starts a new macOS with its window does it to set it up.
    func beginSetup() { if bundle.meta.needsSetup == true { takeControl() } }

    func releaseControl(_ why: String) {
        guard control.held else { return }
        control.release()
        events.append(GuestEvent(.controlReleased, source: .host, details: why)); log("control given back: \(why)"); journal?.person("control.released")
        controlChanged()
    }

    func personActed() { control.personActed() }

    private var clock: Task<Void, Never>?
    private func controlChanged() {
        screenWindow.update()
        clock?.cancel()
        guard control.held else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled, let self {
                if control.phase() == .over { return releaseControl("nobody used it") }
                screenWindow.update()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: Pausing

    private var pausedAt: SuspendingClock.Instant?
    /// The part of the guest tools in the session of the user, if the VM was ready when it was paused.
    private weak var readyWith: GuestConnection?

    /// Holds the VM where it is. It keeps its memory, its place among the two VMs, and its links.
    func pause() async throws {
        try await power.pause(after: queue) { [self] in
            // Both would run into their time limits.
            try PermissionMethods.refuse("vm.pause"); try UpdateMethods.refuse(Request(id: 0, method: "vm.pause"))
            if !Control.trusted { try agentActs() }
            guard bundle.meta.growth == nil else { throw ViyError(.badRequest, "macOS in the VM is still taking the new space on its disk.", hint: "Try again in a minute.") }
        }
    }

    private func holdMachine() async throws {
        input.letGo()
        guest.pause(true)
        do { try await vm.pause() } catch { guest.pause(false); throw ViyError(.vmFailed, "The VM was not paused: \(error.localizedDescription)") }
        guest.interrupt()
        readyWith = state == .guestReady ? guest.parts[.session] : nil
        pausedAt = .now; rests += 1
    }

    /// Lets a paused VM go on, and returns when it is as usable as before.
    func resume() async throws {
        try await queue.runForClient { [self] in
            if !Control.trusted { try agentActs() }
            guard try await power.resume() else { return }
            setClock(); await clockSet?.value
            await oldNames.forget()
            // Nothing in the guest has changed, so it is not tried again whether the mouse and the desktop work.
            if let session = readyWith {
                await networkBack()
                if state == .running, guest.parts[.session] === session { state = .guestReady }
            }
            guestChanged()
        }
    }

    private func letMachineGoOn() async throws {
        do { try await vm.resume() } catch { throw ViyError(.vmFailed, "The VM did not go on: \(error.localizedDescription)", hint: "Try again, or switch it off with: viy stop <vm> --force") }
        guest.pause(false)
        if let p = pausedAt { let s = p.duration(to: .now) / .seconds(1); rested += s; pausedAt = nil; log("went on after a pause of \(String(format: "%.1f", s)) s") }
        clockIsLate = true; networkIsLate = true; networkWait = nil
    }

    // MARK: Stopping

    private var ended = false
    private var endWaiters: [CheckedContinuation<Void, Never>] = []

    /// Writes the VM's memory into a file and switches it off. When that fails, the VM goes on.
    func save() async throws {
        guard !ended, state == .running || state == .guestReady || state == .paused else { throw ViyError(.vmNotRunning, "The VM is not running.") }
        guard !inRecovery else { throw ViyError(.badRequest, "The state of macOS Recovery can't be saved.", hint: "Stop the VM instead.") }
        guard bundle.meta.growth == nil else { throw ViyError(.badRequest, "macOS in the VM is still taking the new space on its disk.", hint: "Try again in a minute.") }
        guard !extraDisks else { throw ViyError(.badRequest, "The VM was started with an extra disk, so its state can't be saved.", hint: "Shut it down and start it without the disk.") }
        guard !extraShares else { throw ViyError(.badRequest, "The VM was started with a shared folder for this run only, so its state can't be saved: the next start would not have the folder.", hint: "Shut it down and start it without --share. A folder in its settings can stay: viy set \(bundle.name) --share <folder>") }
        do { try configuration.validateSaveRestoreSupport() } catch { throw ViyError(.badRequest, "The state of this VM can't be saved: \(error.localizedDescription)") }
        // For the moment in which the guest hangs up: see `GuestHub.hangUp`.
        let wasPaused = state == .paused
        guard try await power.leave(for: .saving, goOn: true) != nil else { throw ViyError(.vmNotRunning, "The VM is not running.") }
        if wasPaused { await oldNames.forget() }
        await finishLooking()
        if recorder != nil { _ = try? await stopRecording() }
        do {
            // After the input that came before, so that no key stays pressed.
            // The rules first: a state without them would go on in another network.
            bundle.meta.network = network?.rules; try bundle.save()
            try await queue.run(always: true) { [self] in await guest.hangUp(); try await SavedState(bundle).write(vm) }
        } catch {
            if vm.state == .paused { try? await vm.resume(); clockIsLate = true }
            bundle.meta.network = nil; keepMeta()
            state = .running; guestChanged()
            throw error as? ViyError ?? ViyError(.vmFailed, "The state was not saved: \(error.localizedDescription)", hint: "The VM goes on. Is there room on the disk for its memory?")
        }
        log("saved the state")
        // The file is whole, so whatever comes now, the VM must not run on.
        try? await vm.stop()
        end(nil, as: .saved)
    }

    /// Shuts the guest down through its tools. Without them macOS only shows a dialog, which gets its button clicked.
    func stop(force: Bool) async throws {
        if ended { return }
        guard let before = try await power.leave(for: .stopping, goOn: !force) else { return }
        if !force { setClock() }
        await finishLooking()
        if force {
            do { try await vm.stop() } catch { if !ended { state = before }; throw ViyError(.vmFailed, "The VM did not stop: \(error.localizedDescription)") }
            end(nil)
            return
        }
        var asked = false
        if guest.parts[.root] != nil {
            do { _ = try await guest.call(.root, "power.shutdown", timeout: 5); asked = true } catch { log("the guest tools did not take the shutdown: \(error)") }
        }
        if !asked { do { try vm.requestStop() } catch { state = before; throw ViyError(.vmFailed, "The guest can't be asked to stop: \(error.localizedDescription)", hint: "Use --force.") } }
        clickedShutDown = false; unfinishedSetup = false; stops += 1
        let clicker = Task { if !asked { await Control.$trusted.withValue(true) { await clickShutDown() } } }
        // The guest tools put the settings on the disk first, which takes some seconds while macOS is busy after a login.
        let timer = Task { try? await Task.sleep(for: .seconds(45)); wakeWaiters() }
        if !ended { await withCheckedContinuation { endWaiters.append($0) } }
        clicker.cancel(); timer.cancel()
        guard ended else {
            unfinishedSetup = false
            state = .running; guestChanged()
            throw ViyError(.timeout, "The guest did not shut down in 45 seconds.", hint: asked || clickedShutDown
                ? "Look at a screenshot, or use --force (unsaved work is lost)."
                : "Nothing on its screen asked about the shutdown in English. Look at a screenshot: the first pages of Setup Assistant take no such request, and nothing is lost there with --force.")
        }
    }

    /// The files of the VM are closed for good, also when the disk is back at once. Running on, it could only lose more, and nobody could reach
    /// it: its lock and its folder are free for others.
    func diskWentAway() async {
        guard !ended, lost == nil else { return }
        lost = ViyError(.vmFailed, "The disk with the files of this VM went away, so the VM was switched off.", hint: "Connect the disk and start the VM again.")
        state = .stopping
        // It may wait for its disk and never answer.
        let limit = Task { try? await Task.sleep(for: .seconds(5)); if !Task.isCancelled { end(lost) } }
        try? await vm.stop()
        limit.cancel(); end(lost)
    }
    private var lost: ViyError?

    private var clickedShutDown = false, stops = 0
    /// Setup Assistant said that it was not finished, and was told to shut down all the same.
    private var unfinishedSetup = false

    private func clickShutDown() async {
        let stop = stops
        let goesOn = { [self] in !ended && state == .stopping && stop == stops }
        await ShutDownClicker(inRecovery: { [self] in inRecovery }, goesOn: goesOn, viaTools: { [self] in
            guard guest.parts[.root] != nil, (try? await guest.call(.root, "power.shutdown", timeout: 5)) != nil else { return false }
            log("the guest tools came and shut the VM down"); clickedShutDown = true
            return true
        }, texts: { [self] in
            guard let frame = try? await fullFrame() else { return nil }
            do { return try await Task.detached(operation: { try TextRecognizer.shared.readClosely(frame) }).value } catch { log("can't look for the guest's shutdown dialog: \(error)"); return nil }
        }, ask: { [self] in
            log("nothing asks about the shutdown, asking again"); try? vm.requestStop()
        }, click: { [self] x, y in
            let plan = InputPlan(width: width, height: height, naturalScrolling: true)
            // Other input may come first, and take longer than somebody waits.
            _ = try? await queue.run { [self] in if goesOn() { try await press(plan.steps([.click(x: x, y: y)])) } }
        }, found: { [self] unfinished in
            log("clicking Shut Down in the guest's dialog"); clickedShutDown = true
            if unfinished { unfinishedSetup = true }
        }).run()
    }

    private func wakeWaiters() { let w = endWaiters; endWaiters = []; w.forEach { $0.resume() } }

    private func end(_ error: ViyError?, as off: VMState = .stopped) {
        guard !ended else { return }
        let error = lost ?? error
        ended = true
        clock?.cancel(); control.release(); network?.close()
        state = error == nil ? off : .failed
        wakeWaiters()
        guard recorder != nil else { return onEnd(error) }
        // The film gets its end before the process does.
        Task { _ = try? await stopRecording(); onEnd(error) }
    }

    nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        MainActor.assumeIsolated {
            // Somebody was there and shut it down; the guest tools may never come.
            if bundle.meta.needsSetup != nil, !inRecovery, !unfinishedSetup { bundle.meta.needsSetup = nil; keepMeta() }
            end(nil)
        }
    }
    nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: any Error) {
        let text = error.localizedDescription
        MainActor.assumeIsolated { end(ViyError(.vmFailed, "The VM stopped with an error: \(text)")) }
    }
}

/// The dialog that macOS shows when asked to shut down.
enum ShutDownDialog {
    static let appleMenu = (x: 27.0, y: 12.0)

    /// macOS Recovery takes no notice of the request. Its first screen has the button, with "Restart" to the right of it, and
    /// after that the Apple menu has the item, right under "Restart". Its icons on macOS 26 are read as a character before the name.
    static func inRecovery(_ texts: [RecognizedText]) -> (x: Double, y: Double)? {
        func item(_ t: RecognizedText, _ name: String) -> Bool { t.frame.x < 200 && t.text.hasSuffix(name) && t.text.count <= name.count + 2 }
        return texts.first { t in
            texts.contains { r in
                let right = r.center.x - t.center.x, up = t.center.y - r.center.y
                return t.text == "Shut Down" && r.text == "Restart" && abs(up) < t.frame.height && right > 0
                    || item(t, "Shut Down") && item(r, "Restart") && abs(r.frame.x - t.frame.x) < t.frame.height && up > 0 && up < t.frame.height * 4
            }
        }?.center
    }

    /// The centre of its "Shut Down" button. "Restart" and "Cancel" next to it tell it from other text:
    /// on the same row on macOS 13, in a column under it on macOS 27. Setup Assistant then asks once more: "Do you want to shut down your
    /// computer?" with only "Cancel" beside the button on macOS 14.6.1, "Shut down your Mac?" with "Continue Setup" over it on 27.3.1.
    static func button(in texts: [RecognizedText]) -> (x: Double, y: Double)? { find(in: texts).map { ($0.x, $0.y) } }

    /// `unfinished` tells the question of Setup Assistant from the usual one.
    static func find(in texts: [RecognizedText]) -> (x: Double, y: Double, unfinished: Bool)? {
        func row(_ t: RecognizedText, has name: String) -> Bool {
            texts.contains { $0.text == name && abs($0.center.y - t.center.y) < t.frame.height }
        }
        func below(_ t: RecognizedText, has name: String) -> Bool {
            texts.contains { $0.text == name && abs($0.center.x - t.center.x) < t.frame.height && (1..<t.frame.height * 12).contains($0.center.y - t.center.y) }
        }
        func asked(_ t: RecognizedText) -> Bool {
            texts.contains { $0.text.hasPrefix("Do you want to shut down") && (1..<t.frame.height * 12).contains(t.center.y - $0.center.y) }
        }
        func setupAbove(_ t: RecognizedText) -> Bool {
            texts.contains { $0.text == "Continue Setup" && abs($0.center.x - t.center.x) < t.frame.height && (1..<t.frame.height * 6).contains(t.center.y - $0.center.y) }
        }
        for t in texts where t.text == "Shut Down" {
            if row(t, has: "Cancel") && asked(t) || setupAbove(t) { return (t.center.x, t.center.y, true) }
            if ["Cancel", "Restart"].allSatisfy({ row(t, has: $0) }) || ["Cancel", "Restart"].allSatisfy({ below(t, has: $0) }) { return (t.center.x, t.center.y, false) }
        }
        return nil
    }
}
