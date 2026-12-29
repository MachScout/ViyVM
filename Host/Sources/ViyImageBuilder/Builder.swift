import CoreGraphics
import CoreText
import Foundation
import Synchronization
import ViyCore
import ViyProtocol

/// What becomes a VM of its own at the end, not an image.
public struct NewMachine: Codable, Sendable, Equatable {
    /// Applied at the end: the automatic setup knows places on the usual screen only.
    public var display = ScreenSize(1280, 800)
    /// One of the folders for VMs; nil is the main one.
    public var folder: URL?
    /// Go through the first start, make a user and install the guest tools. Otherwise a person does that.
    public var automatic = false
    public init(display: ScreenSize = ScreenSize(1280, 800), folder: URL? = nil, automatic: Bool = false) { self.display = display; self.folder = folder; self.automatic = automatic }
}

/// The hardware model. The old one has a UDID that is known beforehand; systems before the new one run on nothing else.
public enum ModelChoice: String, Codable, Sendable, CaseIterable { case auto, v1, v2 }

public struct BuildOptions: Codable, Sendable, Equatable {
    /// Either a known version or a file.
    public var release: Release?, file: URL?
    public var identity: NewIdentity?
    public var diskGB = 128, cpus = 4, memoryGB = 8
    public var accessibility = false
    /// JSON with the user. Without it the user comes from the credentials, or is made up and kept there.
    public var accountFile: URL?
    /// Or this account of the credentials.
    public var accountName: String?
    public var machine: NewMachine?
    public var model: ModelChoice?
    /// An image is always set up.
    public var automatic: Bool { machine?.automatic ?? true }
    public init(release: Release? = nil, file: URL? = nil) { self.release = release; self.file = file }

    func check() throws {
        guard (release != nil) != (file != nil) else { throw ViyError(.badRequest, "Say which macOS: a version or an .ipsw file.") }
        guard (32...8192).contains(diskGB) else { throw ViyError(.badRequest, "The disk has to be of 32 to 8192 GB.") }
        guard (2...64).contains(cpus), (4...256).contains(memoryGB) else { throw ViyError(.badRequest, "A VM needs 2 to 64 CPUs and 4 to 256 GB of memory.") }
        if let release, let major = Int(release.version.prefix { $0 != "." }) { try check(major) }
        if model == .v2, identity != nil { throw ViyError(.badRequest, "An ECID can be chosen only for the hardware model v1.") }
        if let asks = release?.model { try checkModel(asks, release!.version) }
        if let machine { try machine.display.check() }
        if let identity, !Installer.supports(identity.model) { throw ViyError(.badVM, "This Mac does not support the hardware model of that identity.") }
    }
    func check(_ major: Int) throws {
        if automatic { return try Builder.checkFirstStart(major) }
        guard major >= 13 else { throw ViyError(.badRequest, "ViyVM works with macOS 13 and later.") }
    }
    /// `asks`: the model that the IPSW wants.
    func checkModel(_ asks: Int?, _ version: String) throws {
        guard model == .v2, asks == 1 else { return }
        throw ViyError(.badRequest, "macOS \(version) runs only on the hardware model v1.", hint: "Leave out --model, or use --model v1.")
    }
}

/// `build.json`: what is being built and how far it is. It stays when a build fails, for going on.
public struct BuildRecord: Codable, Sendable, Equatable {
    public var options: BuildOptions
    /// The user of `viy` agreed to Apple's license for this macOS.
    public var licenceAccepted: Date
    public var done: [BuildStage] = []
    public var stage: BuildStage?
    /// Of the stage, 0 to 1, where it can be told.
    public var progress: Double?
    public var note: String?
    public var error: ViyError?
    /// The user was made up for this image, so its entry goes away with a build that is given up.
    public var madeAccount = false
    /// One was given on standard input and kept.
    public var keptAccount: Bool?
    /// The process that builds; it says nothing once the lock is free.
    public var pid: Int32?

    public var stages: [BuildStage] { options.automatic ? BuildStage.allCases.filter { $0 != .accessibility || options.accessibility } : [.ipsw, .install] }
    /// The commands about it begin with this.
    var command: String { options.machine == nil ? "viy image build" : "viy create" }

    static func url(_ folder: URL) -> URL { folder.appending(path: "build.json") }
    public static func read(_ folder: URL) -> BuildRecord? { (try? Data(contentsOf: url(folder))).flatMap { try? JSONDecoder().decode(BuildRecord.self, from: $0) } }
    func write(_ folder: URL) throws { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; try e.encode(self).write(to: Self.url(folder), options: .atomic) }
}

extension Home {
    /// Builds that are going on or have stopped half-way.
    public func builds() -> [(name: String, record: BuildRecord, runs: Bool)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: buildsFolder.path)) ?? []).sorted().compactMap { name in
            let folder = buildsFolder.appending(path: name)
            return BuildRecord.read(folder).map { (name, $0, VMLock.isHeld(folder)) }
        }
    }
}

/// Makes an image or a VM from an IPSW file without a person. After every stage the machine is shut down and kept as a clone, so a
/// build that failed goes on from the last good one.
public final class Builder {
    public enum Event: Sendable { case stage(BuildStage, Int, of: Int), progress(Double), note(String) }

    public let home: Home, name: String
    private let store: any CredentialStore, program: URL, tell: @Sendable (Event) -> Void
    private var record: BuildRecord

    private var folder: URL { home.buildsFolder.appending(path: name) }
    /// The machine is made on the disk where it will stay.
    private var work: URL { record.options.machine?.folder?.appending(path: ".build-\(name)") ?? folder }
    private var place: URL { record.options.machine?.folder ?? home.folder(.vms) }
    private var checkpoint: URL { work.appending(path: "machine") }
    private let checkText: @Sendable () throws -> Void
    /// The VM that a stage works in. A person can look at it and help: viy show build-<name>.
    public var vmName: String { Self.vmName(name) }
    public var identity: NewIdentity? { record.options.identity }
    /// How to look at it from another terminal.
    public var follow: [String] {
        let machine = record.options.machine != nil
        return ["Follow it from another terminal:", "  \(machine ? "viy list" : "viy image list")", "  tail -f \(ShellWord.told(Self.log(name, home).path))"]
            + (record.options.automatic ? ["  viy show \(vmName)     its screen. Until it is finished the VM has this name; it is there from the first start of macOS on"] : [])
    }
    public static func vmName(_ image: String) -> String { Making.vmName(image) }

    /// A new build. Nothing is downloaded or started yet. A `user` that is given is kept in the credentials as `macos:<name>`: a build may go on days later.
    public init(new name: String, _ options: BuildOptions, user: GuestAccount? = nil, home: Home, store: any CredentialStore = Credentials.store(), program: URL = Programs.viy, checkText: @escaping @Sendable () throws -> Void = Builder.checkText, tell: @escaping @Sendable (Event) -> Void = { _ in }) throws {
        self.name = name; self.home = home; self.store = store; self.program = program; self.tell = Self.logged(Self.log(name, home), tell); self.checkText = checkText
        var options = options
        // Known from the beginning, and the same when the build goes on.
        if options.model == .v1, options.identity == nil { options.identity = NewIdentity(ecid: MachineIdentity.randomECID()) }
        try options.check()
        if options.machine != nil {
            let place = try home.target(.vms, name, in: options.machine?.folder).deletingLastPathComponent()
            options.machine?.folder = place.path == home.folder(.vms).path ? nil : place
        }
        record = BuildRecord(options: options, licenceAccepted: Date())
        try Home.check(name: Self.vmName(name))
        let image = try home.bundleURL(.images, name)
        guard options.machine != nil || !FileManager.default.fileExists(atPath: image.path) else { throw ViyError(.vmExists, "The image \"\(name)\" already exists.", hint: "Choose another name or delete it.") }
        guard !FileManager.default.fileExists(atPath: folder.path) else {
            let command = BuildRecord.read(folder)?.command ?? record.command
            throw ViyError(.vmExists, "\"\(name)\" is being built, or a build of it has stopped half-way.", hint: "Go on: \(command) \(name) --continue. Give it up: \(command) \(name) --discard")
        }
        guard !home.names(.vms).contains(vmName) else { throw ViyError(.vmExists, "There is a VM named \"\(vmName)\", which the build needs.", hint: "Delete it or choose another name.") }
        if !options.automatic {} else if let file = options.accountFile { _ = try GuestAccount(file: file) } else {
            let account = options.accountName ?? "macos:\(name)"
            if let user {
                try user.keep(account, store)
                record.keptAccount = true
            } else if options.accountName != nil { _ = try GuestAccount(store.find(account), named: account) } else if let c = try store.read(account) { _ = try GuestAccount(c, named: account) } else {
                try Self.makeAccount(account, store)
                record.madeAccount = true
            }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try record.write(folder)
    }

    /// What it has done so far, line by line, for `tail -f`. It goes away with the build.
    public static func log(_ name: String, _ home: Home) -> URL { home.buildsFolder.appending(path: "\(name)/build.log") }
    private static func logged(_ file: URL, _ tell: @escaping @Sendable (Event) -> Void) -> @Sendable (Event) -> Void {
        let shown = Mutex(-10)
        return { e in
            let line: String? = shown.withLock { shown in
                switch e {
                case .stage(let s, let n, let all): shown = -10; return "[\(n)/\(all)] \(s.title)"
                case .note(let t): shown = -10; return "      \(t)"
                case .progress(let p):
                    let percent = Int(p * 100)
                    guard percent >= shown + 10 else { return nil }
                    shown = percent; return "      \(percent)%"
                }
            }
            if let line { append("\(Date().formatted(.iso8601.timeZone(separator: .omitted).time(includingFractionalSeconds: false)))  \(line)\n", to: file) }
            tell(e)
        }
    }
    private static func append(_ text: String, to file: URL) {
        let fd = open(file.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        Data(text.utf8).withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }

    /// A build that has stopped half-way.
    public init(existing name: String, home: Home, store: any CredentialStore = Credentials.store(), program: URL = Programs.viy, checkText: @escaping @Sendable () throws -> Void = Builder.checkText, tell: @escaping @Sendable (Event) -> Void = { _ in }) throws {
        self.name = name; self.home = home; self.store = store; self.program = program; self.tell = Self.logged(Self.log(name, home), tell); self.checkText = checkText
        try Home.check(name: name)
        guard let r = BuildRecord.read(home.buildsFolder.appending(path: name)) else { throw ViyError(.vmNotFound, "No build of \"\(name)\".", hint: "See: viy image list") }
        record = r
    }

    /// The first start goes by what is written on the screen, and on some Macs the system can't read it. Better known before 25 GB are downloaded.
    @Sendable public static func checkText() throws {
        let c = CGContext(data: nil, width: 600, height: 120, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 600, height: 120))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Accessibility", attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 40, nil)]))
        c.textPosition = CGPoint(x: 40, y: 45); CTLineDraw(line, c)
        // The first use on a Mac prepares the model, which takes a minute or more.
        let texts: [RecognizedText]
        do { texts = try TextRecognizer.shared.read(c.makeImage()!, timeout: 240) } catch { throw noText((error as? ViyError)?.message ?? "\(error)") }
        guard texts.contains(where: { $0.text == "Accessibility" }) else { throw noText("it read \"\(texts.map(\.text).joined(separator: " "))\" instead of \"Accessibility\".") }
    }
    private static func noText(_ why: String) -> ViyError {
        ViyError(.internalError, "macOS can't be set up automatically on this Mac, because its text recognition does not work: \(why)", hint: "Make a VM that you set up yourself: viy create <name> --ipsw … without --auto.")
    }

    /// Whether ViyVM knows the first start of this macOS.
    public static func canSetUp(_ major: Int) -> Bool { (try? checkFirstStart(major)) != nil }
    static func checkFirstStart(_ major: Int) throws { if major < 27 { _ = try Recipe.setup(major: major) } }

    private static func makeAccount(_ name: String, _ store: any CredentialStore) throws {
        let new = GuestAccount.made()
        try store.write(name, Credential(fields: ["login": Secret(new.user), "password": new.password]))
    }
    /// Before the long stages, not after them. A made account that is gone is made again while no machine has that user yet.
    func checkAccount() throws {
        guard record.options.automatic, !Set(record.done).isSuperset(of: record.stages.filter { [.firstStart, .tools, .accessibility].contains($0) }) else { return }
        if record.madeAccount, !record.done.contains(.firstStart), !home.names(.vms).contains(vmName), try store.read("macos:\(name)") == nil { try Self.makeAccount("macos:\(name)", store) }
        _ = try account()
    }
    private func account() throws -> GuestAccount {
        if let file = record.options.accountFile { return try GuestAccount(file: file) }
        let own = record.options.accountName ?? "macos:\(name)"
        return try GuestAccount(store.find(own), named: own)
    }

    private func lock() throws -> VMLock {
        do { return try VMLock(folder, .exclusive) } catch { throw ViyError(.vmInUse, "\"\(name)\" is being built right now.", hint: "See: viy image list") }
    }

    /// Goes through the stages that are not done yet, and gives the finished image.
    public func run() throws -> VMBundle {
        let lock = try lock(); defer { lock.release() }
        // Another process may have gone on with it.
        if let now = BuildRecord.read(folder) { record = now }
        // Preparing the model takes a minute or more for a new build of viy-ocr; installing macOS leaves time for that.
        if record.options.automatic { TextRecognizer.shared.warmUp() }
        if let far = record.options.machine?.folder {
            guard FileManager.default.fileExists(atPath: far.path) else { throw Self.away(far) }
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        }
        let again = record.error != nil || record.stage != nil
        record.error = nil; record.pid = getpid()
        try checkAccount()
        for (i, stage) in record.stages.enumerated() where !record.done.contains(stage) {
            let first = record.stage == stage && again
            record.stage = stage; record.progress = nil; record.note = nil
            try record.write(folder)
            tell(.stage(stage, i + 1, of: record.stages.count))
            do { try performTwice(stage, again: first) } catch {
                var e = error as? ViyError ?? ViyError(.internalError, "\(error)")
                let left = home.names(.vms).contains(vmName) ? " The VM \(vmName) is left as it is: viy show \(vmName)." : ""
                e.hint = [e.hint, "Go on: \(record.command) \(name) --continue. Give it up: \(record.command) \(name) --discard." + left].compactMap { $0 }.joined(separator: " ")
                record.error = e; try? record.write(folder)
                Self.append("failed: \(e.message)\n", to: Self.log(name, home))
                throw e
            }
            record.done.append(stage)
            try record.write(folder)
        }
        do { return try finish() } catch {
            record.error = error as? ViyError ?? ViyError(.internalError, "\(error)"); try? record.write(folder)
            throw error
        }
    }
    private static func away(_ folder: URL) -> ViyError { ViyError(.badRequest, "\(folder.path) is not there. Its disk may be disconnected.", hint: "Connect the disk with this folder.") }

    /// The account that was given on standard input for a build stays after it: nobody can tell whether it is still the same one, and ViyVM can't make it anew.
    public var accountLeft: String? { record.keptAccount == true && (try? store.read("macos:\(name)")) != nil ? "macos:\(name)" : nil }

    /// Throws away a build and its VM. The IPSW file stays.
    public func discard() throws {
        let lock = try lock()
        if let far = record.options.machine?.folder, !FileManager.default.fileExists(atPath: far.path) { throw Self.away(far) }
        try removeVM()
        if work != folder { try? FileManager.default.removeItem(at: work) }
        let account = "macos:\(name)"
        // Somebody may have put another one there meanwhile.
        if record.madeAccount, let c = try? store.read(account), GuestAccount.isMade(c) { try? store.remove(account) }
        let gone = home.buildsFolder.appending(path: ".deleted-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: folder, to: gone)
        lock.release()
        try FileManager.default.removeItem(at: gone)
    }

    // MARK: Stages

    private func note(_ text: String) { record.note = text; try? record.write(folder); tell(.note(text)) }

    /// A stage in the guest begins from the last good machine, so it can simply be done once more: now and then the menu bar of a new
    /// desktop stays empty until the next start, or a click gets lost.
    private func performTwice(_ stage: BuildStage, again: Bool) throws {
        do { try perform(stage, again: again) } catch {
            guard Self.isWorthRepeating(error, stage, goesOn: again) else { throw error }
            note("doing this step once more, because the first time it failed: \((error as? ViyError)?.message ?? "\(error)")")
            try perform(stage, again: false)
        }
    }
    /// A VM in which a person has gone past a screen by hand must not be thrown away.
    static func isWorthRepeating(_ error: any Error, _ stage: BuildStage, goesOn: Bool) -> Bool {
        !goesOn && (error as? ViyError)?.code == .timeout && [.firstStart, .tools, .accessibility, .check].contains(stage)
    }

    private func perform(_ stage: BuildStage, again: Bool) throws {
        // Progress comes from other threads, and the file is written by this one only when the stage changes; the app reads `progress`.
        let live = Live(folder: folder, record: record, tell: tell)
        switch stage {
        case .ipsw:
            if let release = record.options.release {
                if record.options.automatic { live.note("trying the text recognition"); try checkText() }
                record.options.file = try release.fetch(home, note: { live.note($0) }, progress: Watch { live.progress($0) }.tell)
            }
            // With the file known, going on does not look for it again.
            let image = try RestoreImage(record.options.file!)
            try record.options.check(image.major)
            try record.options.checkModel(image.modelVersion, image.version)
            if record.options.automatic, record.options.release == nil { note("trying the text recognition"); try checkText() }
            note("macOS \(image.version) (\(image.build))")
        case .install:
            let image = try RestoreImage(record.options.file!), o = record.options, new = work.appending(path: "installing")
            try? FileManager.default.removeItem(at: new); try? FileManager.default.removeItem(at: checkpoint)
            // The installer restarts its machine, and a third one could take the place meanwhile.
            guard home.placesTaken(except: name) < 2 else { throw Installer.noPlace }
            if let other = home.installing(o.identity, except: name) {
                throw ViyError(.identityInUse, "\"\(other)\" is installing macOS with the same ECID right now, and the installer can't tell the two machines apart.", hint: "Wait until it has installed macOS: viy image list.")
            }
            try needRoom(40_000_000_000, at: work, what: "macOS and its clones")
            for attempt in 1... {
                do { try Installer.install(image, identity: o.identity, disk: o.diskGB, cpus: o.cpus, memory: UInt64(o.memoryGB) << 30, into: new) { live.progress($0) }; break } catch {
                    guard attempt < 4, Installer.isWorthAnotherTry(error) else { throw error }
                    live.note("Apple's signing server did not answer; trying again")
                    try? FileManager.default.removeItem(at: new); sleep(15)
                }
            }
            try FileManager.default.moveItem(at: new, to: checkpoint)
        case .firstStart: try inGuest(goOn: again) { d, running in try firstStart(d, running) }
        case .tools:
            let account = try account(), old = try major() < 27
            try inGuest { d, _ in try d.installTools(disk: Programs.guestToolsDisk, account: account, autoLogin: old) }
        case .accessibility:
            let account = try account()
            try inGuest { d, _ in try d.grantAccessibility(account) }
        case .check: try inGuest(keep: false) { d, _ in try check(d) }
        }
    }

    private func major() throws -> Int { Int(try VMBundle(url: checkpoint).meta.os?.prefix { $0 != "." } ?? "") ?? 0 }

    private func removeVM() throws {
        guard home.names(.vms).contains(vmName) else { return }
        if VMLock.isHeld(try home.bundleURL(.vms, vmName)) { try home.stop(vmName, force: true) }
        try home.deleteVM(vmName)
    }

    /// Works in a clone of the last good machine, which then takes its place. With `goOn` a VM left running is used as it is,
    /// so that a person can go past a screen that the recipe does not know.
    private func inGuest(goOn: Bool = false, keep: Bool = true, _ body: (GuestDriver, Bool) throws -> Void) throws {
        let d = Quiet(home: home, name: vmName, program: program) { [weak self] in self?.note($0) }
        d.account = try? account()
        let vm = place.appending(path: vmName), running = goOn && home.names(.vms).contains(vmName) && VMLock.isHeld(vm)
        if running { try d.connect() } else {
            try removeVM()
            // Agents can reach it like any other VM.
            try Home.copy(VMBundle(url: checkpoint), to: vm, rules: home.policy(nil))
        }
        try body(d, running)
        if keep {
            let next = work.appending(path: "next")
            try? FileManager.default.removeItem(at: next)
            try Home.copy(VMBundle(url: vm), to: next)
            // They were those for new VMs, and an image has none of its own.
            try Home.changePolicy(in: next) { $0 = Policy() }
            guard renamex_np(next.path, checkpoint.path, UInt32(RENAME_SWAP)) == 0 else { throw ViyError(.internalError, "Can't keep the machine: \(String(cString: strerror(errno))).") }
            try? FileManager.default.removeItem(at: next)
        }
        try d.remove()
    }

    private func firstStart(_ d: GuestDriver, _ running: Bool) throws {
        let account = try account()
        if try major() >= 27 {
            if !running { try d.start(firstBoot: .account(user: account.user, password: account.password, fullName: account.fullName)) }
            try d.waitDesktop(400)
        } else {
            if !running { try d.start() }
            try RecipeRunner(recipe: .setup(major: major()), account: account, note: { [weak self] in self?.note($0) }).run(on: d) { d.menu(of: "Finder", in: $0) != nil }
            try d.waitDesktop(120)
        }
        // The first login is still setting things up behind the desktop.
        sleep(10)
        // Without guest tools the dialog of macOS has to be read to be clicked, which may not work at the first try.
        do { try d.stop() } catch { d.log("still on, trying again"); try d.stop() }
    }

    private func check(_ d: GuestDriver) throws {
        try d.start(waitForGuest: true)
        try d.waitDesktop()
        let s = try d.status()
        guard s.guest.count == 2 else { throw d.failed("only one part of the guest tools answers") }
        guard s.accessibility == record.options.accessibility else { throw d.failed("Accessibility is \(s.accessibility.map(String.init) ?? "unknown"), expected \(record.options.accessibility)") }
        let b = try VMBundle(url: checkpoint)
        let hardware = try d.exec("/usr/sbin/system_profiler", "SPHardwareDataType").output
        let udid = hardware.split(separator: "\n").first { $0.contains("Provisioning UDID") }?.split(separator: ":").last?.trimmingCharacters(in: .whitespaces)
        if let expected = MachineIdentity.udid(model: b.config.hardwareModel, identifier: b.config.machineIdentifier) {
            guard udid?.uppercased() == expected else { throw d.failed("the Provisioning UDID is \(udid ?? "not told"), expected \(expected)") }
        }
        try d.noWindows(after: 5)
        if let udid { note("Provisioning UDID \(udid)") }
        try d.stop()
    }

    private func finish() throws -> VMBundle {
        var b = try VMBundle(url: checkpoint)
        let origin = record.options.release.map { "macOS \($0.version) (\($0.build))" } ?? record.options.file!.lastPathComponent
        b.meta.origin = origin
        // The stage before this one has compared it with what the guest tools say.
        if record.options.automatic { b.meta.accessibility = record.options.accessibility }
        if record.options.automatic, record.options.accountFile == nil { b.meta.macAccount = record.options.accountName ?? "macos:\(name)" }
        try b.save()
        if let machine = record.options.machine {
            b.config.display = (machine.display.width, machine.display.height)
            b.meta.needsSetup = machine.automatic ? nil : true
            try b.save()
            let target = place.appending(path: name)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try home.giveNewRules(to: checkpoint)
            guard renamex_np(checkpoint.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                throw errno == EEXIST ? ViyError(.vmExists, "There is a VM \"\(name)\" meanwhile.", hint: "Rename it or delete it, then go on: viy create \(name) --continue") : ViyError(.internalError, "Can't create \(target.path): \(String(cString: strerror(errno))).")
            }
            if work != folder { try? FileManager.default.removeItem(at: work) }
            throwAway()
            return try VMBundle(url: target)
        }
        // The image takes the name of its folder as origin of its clones; its own origin is the IPSW.
        var image = try Home.copy(b, to: home.bundleURL(.images, name))
        image.meta.origin = origin
        try image.save()
        throwAway()
        return image
    }
    private func throwAway() {
        let gone = home.buildsFolder.appending(path: ".deleted-\(UUID().uuidString)")
        guard (try? FileManager.default.moveItem(at: folder, to: gone)) != nil else { return }
        try? FileManager.default.removeItem(at: gone)
    }
}

extension GuestAccount {
    /// Into the credentials. One that is there already stays: another machine may have that user.
    public func keep(_ name: String, _ store: any CredentialStore) throws {
        guard try store.read(name) == nil else { throw Self.isThere(name) }
        try store.write(name, credential)
    }
    public static func isThere(_ name: String) -> ViyError {
        ViyError(.badRequest, "There is an account \"\(name)\" already.", hint: "It is used without --account. To take another user remove it first: viy credentials remove \(ShellWord.told(name))")
    }
}

/// Passes what the driver says on to the build.
final class Quiet: GuestDriver {
    private let say: (String) -> Void
    init(home: Home, name: String, program: URL, say: @escaping (String) -> Void) { self.say = say; super.init(home: home, name: name, program: program) }
    override func log(_ text: String) { say(hidden(text)) }
}

/// Progress from other threads, into the record and out.
private final class Live: @unchecked Sendable {
    private let lock = NSLock(), folder: URL, tell: @Sendable (Builder.Event) -> Void
    private var record: BuildRecord
    init(folder: URL, record: BuildRecord, tell: @escaping @Sendable (Builder.Event) -> Void) { self.folder = folder; self.record = record; self.tell = tell }
    func progress(_ p: Double) { lock.withLock { record.progress = p; try? record.write(folder) }; tell(.progress(p)) }
    func note(_ n: String) { lock.withLock { record.note = n; record.progress = nil; try? record.write(folder) }; tell(.note(n)) }
}

extension Home {
    /// The build that installs macOS now into a machine with this ECID. Seen on 2026-12-23: of two such installations one fails.
    func installing(_ identity: NewIdentity?, except build: String) -> String? {
        guard let ecid = identity.flatMap({ MachineIdentity.ecid($0.identifier) }) else { return nil }
        return builds().first { $0.name != build && $0.runs && $0.record.stage == .install && $0.record.options.identity.flatMap { MachineIdentity.ecid($0.identifier) } == ecid }?.name
    }

    /// Running VMs, and builds that install macOS now: those have no VM in the list yet.
    func placesTaken(except build: String) -> Int {
        let machines = names(.vms).filter { (try? bundleURL(.vms, $0)).map { VMLock.isHeld($0) && RunRecord.read($0)?.state.isOff == false } ?? false }.count
        return machines + builds().filter { $0.name != build && $0.runs && $0.record.stage == .install }.count
    }
}
