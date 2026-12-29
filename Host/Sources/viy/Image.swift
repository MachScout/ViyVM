import ArgumentParser
import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

struct ImageCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "image", abstract: "Images that VMs are cloned from.", subcommands: [Build.self, Images.self, Make.self, Ready.self, Import.self, Push.self, Pull.self, Remove.self])

    struct Make: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Make an image of a stopped VM.")
        @Argument var vm: String
        @Argument(help: "Name of the new image.") var name: String
        @Flag(help: "Leave out the saved state: VMs from the image boot.") var noState = false
        @OptionGroup var common: Common
        func run() throws { try common.home.makeImage(vm, name: name, state: !noState); common.done("Created the image \(name)") }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete an image for good. VMs made from it are not touched.")
        @Argument var name: String
        @Flag(help: "Do it; without this the command only says what it would delete.") var yes = false
        @OptionGroup var common: Common
        func run() throws {
            let home = common.home, names = try MacAccount.names(image: name, home.open(.images, name).meta)
            guard yes else { throw ViyError(.badRequest, "This would delete the image \(name) for good.", hint: "To do it add --yes.") }
            try home.delete(.images, name)
            common.done("Deleted the image \(name)")
            if let t = AccountUse.afterDeleting(name, names: names, home) { common.tell(t) }
        }
    }

    struct Images: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "Show images, and builds that go on or have stopped half-way.")
        @OptionGroup var common: Common

        struct Row: Encodable { var name, state: String; var tools: VMSummary.Tools?; var registry: RegistryMark?; var os, udid, origin, stage: String?; var savedAt: Date?; var progress: Double?; var error: ViyError? }
        static func rows(_ home: Home) -> [Row] {
            home.list().filter { $0.kind == "image" }.map { Row(name: $0.name, state: $0.state, tools: $0.tools, registry: $0.registry, os: $0.os, udid: $0.udid, origin: $0.origin, savedAt: $0.savedAt, error: $0.error) }
                + home.builds().filter { $0.record.options.machine == nil }.map { b in Row(name: b.name, state: b.runs ? "building" : "stopped", stage: b.record.stage?.rawValue, progress: b.runs ? b.record.progress : nil, error: b.runs ? nil : b.record.error) }
        }
        func run() throws {
            let rows = Self.rows(common.home)
            if common.json { return Output.json(rows) }
            if rows.isEmpty { return print("No images in \(common.home.url.path)") }
            for r in rows {
                let detail = [r.os.map { "macOS \($0)" }, r.udid, r.tools.map { $0 == .installed ? "with guest tools" : "guest tools not known" }, r.origin.map { "from \($0)" }, r.registry.map { "in \($0.reference)" }, r.savedAt.map { "copies go on from the desktop of \($0.formatted(date: .numeric, time: .shortened))" }, r.stage.flatMap(BuildStage.init(rawValue:))?.title, r.progress.map { "\(Int($0 * 100))%" }].compactMap { $0 }
                print("\(r.name): \(([r.state] + detail).joined(separator: ", "))")
                if let e = r.error { print("    \(e.message)" + (e.hint.map { "\n    \($0)" } ?? "")) }
            }
        }
    }

    struct Import: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Copy a stopped VM of ViyVM, Tart or VirtualBuddy into the images. The original stays as it is.",
                                                        discussion: """
            A VM that runs is refused, and so is one that is only suspended or whose files can't be locked. ViyVM can't see that a VM on a \
            shared disk runs on another Mac: shut it down there first.

            With --install-tools ViyVM starts a copy, logs in, and installs the guest tools in Terminal there; the image has them at the end. It takes \
            several minutes and one of the two places for running VMs. macOS has to be in English and its keyboard American, the user an \
            administrator who is asked for the password alone, and nothing may open by itself over the desktop.

              viy credentials set macos:work --field login --field password
              viy image import ~/.tart/vms/work work --install-tools

            The user is the account macos:<name> of the credentials, another one with --credentials, or comes with --account. Without \
            --install-tools the steps for doing it by hand are printed at the end.
            """)
        @Argument(help: "Folder of the VM.") var folder: String
        @Argument(help: "Name of the new image.") var name: String
        @Flag(help: "Copy the files when they can't be cloned, as from another volume.") var fullCopy = false
        @Flag(help: "Install the guest tools too.") var installTools = false
        @Flag(help: "Let the guest tools use Accessibility. On macOS 27 that opens the whole system to them; only for test machines.") var accessibility = false
        @OptionGroup var user: UserOptions
        @OptionGroup var common: Common

        func validate() throws { if !installTools, accessibility || user.isGiven { throw ValidationError("--accessibility, --account and --credentials need --install-tools.") } }

        func run() throws {
            let home = common.home, show = BuildProgress(json: common.json), store = Credentials.store(), own = "macos:\(name)"
            // Before the copying, which may take long.
            let source = installTools ? try user.read { show.line($0) } : nil, account = try source.map { try $0.account(own, store) }
            var image = try home.importImage(URL(filePath: folder), name: name, fullCopy: fullCopy)
            if let account, let source {
                show.line("Created the image \(name). Installing the guest tools in a copy of it")
                let known: String? = switch source { case .file: nil; case .typed, .usual: own; case .named(let n): n }
                do { image = try home.installTools(inImage: name, account: account, accountName: known, accessibility: accessibility) { show.tell(.note($0)) } } catch {
                    let e = error as? ViyError ?? ViyError(.internalError, "\(error)")
                    show.over()
                    // The first line is told last; see `Failure`.
                    throw ViyError(e.code, (["The guest tools were not installed: \(e.message)", "By hand:"] + Home.toolsByHand(name).map { "  \($0)" }).joined(separator: "\n"),
                                   hint: [e.hint, "The image \(name) is there without them, and the steps to install them by hand are listed."].compactMap { $0 }.joined(separator: " "))
                }
                if case .typed = source { try account.keep(own, store) }
                return common.done("The image \(name) has the guest tools. Make a VM of it: viy clone \(name) <name>")
            }
            common.done("Created the image \(name)")
            if !common.json, !image.meta.hasTools {
                print("If macOS in it has no guest tools yet, there are no commands, files and elements in its VMs. To install them:")
                Home.toolsByHand(name).forEach { print("  \($0)") }
                print("Or let ViyVM do it: import it again under another name with --install-tools.")
            }
        }
    }

    struct Build: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Make an image from macOS as Apple gives it, with a user, guest tools and settings for testing.",
            discussion: """
            It takes 10 to 20 minutes and one of the two places for running VMs; nobody has to do anything. macOS \(Recipe.systems()) \
            are supported. The IPSW file is downloaded from Apple once and stays in the folder ipsw.

              viy image build ventura --ipsw 13.6 --accept-license
              viy image build latest --ipsw 27 --accessibility --accept-license

            The hardware model comes from the IPSW, with a new ECID. With --model v1, --ecid or --identity-from the machine gets \
            the old model or that of another VM before macOS is installed, so its provisioning UDID is known: 0000FE00-<ECID>.

            The user is the account macos:<name> of the credentials; when there is none, it is made with a random password and kept \
            there. To choose the user yourself: viy credentials set macos:<name> before the build, --credentials, or --account.
            """)
        @Argument(help: "Name of the new image.") var name: String
        @OptionGroup var new: NewMacOptions
        @OptionGroup var common: Common

        func run() throws {
            try new.make(name, common) { $0.accessibility = new.accessibility } done: { print("Created the image \($0.name). Make a VM of it: viy clone \($0.name) <name>") }
        }
    }
}

/// Who the user of a new machine is. A password never stands in the command itself, where every program of this Mac can read it.
struct UserOptions: ParsableArguments {
    @Option(help: ArgumentHelp(#"The user, as {"user": "…", "password": "…", "fullName": "…"}: a JSON file, or - for standard input, which leaves no file behind."#, valueName: "file")) var account: String?
    @Option(help: ArgumentHelp("The user is this account of viy credentials, with login and password.", valueName: "name")) var credentials: String?

    var isGiven: Bool { account != nil || credentials != nil }
    func validate() throws { if account != nil, credentials != nil { throw ValidationError("Use only one of --account and --credentials.") } }

    enum Source {
        /// `macos:<name>` of the credentials.
        case usual
        case named(String), file(URL), typed(GuestAccount)

        /// One that is there. `own` is the usual one.
        func account(_ own: String, _ store: any CredentialStore) throws -> GuestAccount {
            switch self {
            case .typed(let a):
                guard try store.read(own) == nil else { throw GuestAccount.isThere(own) }
                return a
            case .file(let f): return try GuestAccount(file: f)
            case .named(let n): return try GuestAccount(store.find(n), named: n)
            case .usual: return try GuestAccount(store.find(own), named: own)
            }
        }
    }
    func read(input: FileHandle = .standardInput, warn: (String) -> Void) throws -> Source {
        if let credentials { return .named(credentials) }
        guard let account else { return .usual }
        if account == "-" {
            guard isatty(input.fileDescriptor) == 0 else { throw ViyError(.badRequest, "The account comes from standard input, and that is this terminal.", hint: "In a terminal save it first: viy credentials set <account> --field login --field password. Then use --credentials <account>") }
            return .typed(try GuestAccount(json: input.readDataToEndOfFile(), from: "standard input"))
        }
        let file = URL(filePath: account).absoluteURL
        if let w = GuestAccount.warning(file) { warn(w) }
        return .file(file)
    }
}

/// What `viy image build` and `viy create` have in common.
struct NewMacOptions: ParsableArguments {
    @Option(help: "Version of macOS (\(Release.all.map(\.version).joined(separator: ", "))), latest for the newest one from Apple, or an .ipsw file.") var ipsw: String?
    @Option(help: "Hardware model: v1, whose UDID is known beforehand and which macOS before 14 needs, or v2. By itself it is the one that the IPSW asks for.") var model: ModelChoice?
    @Option(help: "ECID for the model v1, for example 0x1122334455667788.") var ecid: String?
    @Option(help: "Take the hardware model and the ECID from this folder of a VM of ViyVM, Tart or VirtualBuddy.") var identityFrom: String?
    @Option(help: "Size of the disk in GB; the file only takes what is used. What is not given comes from viy config new-vm.") var disk: Int?
    @Option(help: "Number of CPUs.") var cpus: Int?
    @Option(help: "Memory in GB.") var memory: Int?
    @Flag(help: "Let the guest tools use Accessibility. On macOS 27 that opens the whole system to them; only for test machines.") var accessibility = false
    @OptionGroup var user: UserOptions
    @Flag(help: "I have read Apple's license for this macOS and agree to it: https://www.apple.com/legal/sla/") var acceptLicense = false
    @Flag(name: .customLong("continue"), help: "Go on with one that has stopped half-way.") var goOn = false
    @Flag(help: "Throw away one that has stopped half-way, with its VM.") var discard = false

    func validate() throws {
        if [ipsw != nil, goOn, discard].filter({ $0 }).count != 1 { throw ValidationError("Use one of --ipsw, --continue and --discard.") }
        if ecid != nil, identityFrom != nil { throw ValidationError("Use only one of --ecid and --identity-from.") }
        if model == .v2, ecid != nil || identityFrom != nil { throw ValidationError("An ECID can be chosen only for the model v1.") }
    }

    func options() throws -> BuildOptions {
        let word = ipsw ?? "", file = word.lowercased().hasSuffix(".ipsw") || word.contains("/")
        if file, !FileManager.default.fileExists(atPath: word) { throw ViyError(.badRequest, "There is no file \(word).") }
        var o = file ? BuildOptions(file: URL(filePath: word).absoluteURL) : BuildOptions(release: word == "latest" ? try Release.latest() : try Release.find(word))
        if let ecid { o.identity = NewIdentity(ecid: try MachineIdentity.parseECID(ecid)) }
        if let identityFrom { o.identity = try NewIdentity(from: URL(filePath: identityFrom)) }
        let usual = (Preferences.read().newVM ?? NewVM()).fitted
        o.diskGB = disk ?? usual.diskGB; o.cpus = cpus ?? usual.cpus; o.memoryGB = memory ?? usual.memoryGB; o.model = model
        return o
    }

    func make(_ name: String, _ common: Common, _ change: (inout BuildOptions) throws -> Void, done: (VMBundle) -> Void) throws {
        let show = BuildProgress(json: common.json), home = common.home
        if discard {
            let b = try Builder(existing: name, home: home), left = b.accountLeft; try b.discard()
            return common.done("Threw away the build of \(name)" + (left.map { ". Its account stays: viy credentials remove \($0)" } ?? ""))
        }
        let builder: Builder
        if goOn { builder = try Builder(existing: name, home: home, tell: { show.tell($0) }) } else {
            guard acceptLicense else {
                throw ViyError(.badRequest, "Installing macOS needs your agreement to Apple's license for it.", hint: "Read it at https://www.apple.com/legal/sla/ and add --accept-license.")
            }
            var o = try options(), typed: GuestAccount?; try change(&o)
            switch try user.read(warn: { show.line($0) }) {
            case .usual: break
            case .file(let f): o.accountFile = f
            case .named(let n): o.accountName = n
            case .typed(let a): typed = a
            }
            builder = try Builder(new: name, o, user: typed, home: home, tell: { show.tell($0) })
            if let id = builder.identity {
                if let udid = id.udid { show.line("Provisioning UDID will be \(udid)") } else { show.line("The identity has a new hardware model: it is not known whether its UDID stays the same.") }
            }
        }
        builder.follow.forEach { show.line($0) }
        let made = try builder.run()
        show.over()
        if common.json { return Output.json(["ok": true]) }
        done(made)
    }
}
extension ModelChoice: ExpressibleByArgument {}

struct Create: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Make a VM with a clean macOS, as Apple gives it.",
        discussion: """
        It takes several minutes and one of the two places for running VMs. The IPSW file is downloaded from Apple once and \
        stays in the folder ipsw. The first start of macOS is yours: viy start <name> --window. Then install the guest tools \
        from the disk that comes with viy start <name> --window --disk <ViyGuestTools.img>.

          viy create sonoma --ipsw ~/Downloads/UniversalMac_14.6.1_23G93_Restore.ipsw --accept-license
          viy create new --ipsw latest --cpus 6 --memory 12 --accept-license

        With --auto ViyVM goes through the first start itself, makes a user and installs the guest tools. That works for \
        macOS \(Recipe.systems()), and takes 10 to 20 minutes. The user is the account macos:<name> of the credentials; when there \
        is none, it is made with a random password and kept there. To choose the user yourself: viy credentials set macos:<name> \
        before, --credentials, or --account.

        Until the VM is finished it has another name, build-<name>. The command says at the beginning how to follow it.

        To make a VM from an image use: viy clone.
        """)
    @Argument(help: "Name of the new VM.") var name: String
    @OptionGroup var new: NewMacOptions
    @Option(help: "Size of the screen, for example 1440x900.") var display: String?
    @Option(help: "Folder for the new VM, one of: viy config folders.") var folder: String?
    @Flag(help: "Go through the first start, make a user and install the guest tools. For macOS \(Recipe.systems()).") var auto = false
    @OptionGroup var common: Common

    func validate() throws { if !auto, new.accessibility || new.user.isGiven { throw ValidationError("--accessibility, --account and --credentials need --auto.") } }

    func run() throws {
        try new.make(name, common) { o in
            let screen = try display.map { try ScreenSize(parsing: $0) } ?? (Preferences.read().newVM ?? NewVM()).fitted.display
            o.machine = NewMachine(display: screen, folder: folder.map { URL(fileURLWithPath: $0) }, automatic: auto); o.accessibility = new.accessibility
        } done: { print($0.meta.needsSetup == true ? "Created the VM \($0.name). Set macOS up in its window: viy start \($0.name) --window" : "Created the VM \($0.name). Start it: viy start \($0.name)") }
    }
}

/// Shows a build in a terminal, or as one line of JSON for each news.
final class BuildProgress: @unchecked Sendable {
    private let json: Bool, terminal = isatty(1) == 1, lock = NSLock(), began = Date()
    private var open = false, shown = -10
    init(json: Bool) { self.json = json }

    struct News: Encodable { var stage: String?; var number, of: Int?; var progress: Double?; var note: String? }
    private func put(_ n: News) { print(String(decoding: (try? JSONEncoder().encode(n)) ?? Data(), as: UTF8.self)) }

    func line(_ text: String) {
        lock.withLock {
            if json { return put(News(note: text)) }
            close(); print(text)
        }
    }
    func over() { lock.withLock { close() } }
    private func close() { if open { print(); open = false } }

    func tell(_ e: Builder.Event) {
        lock.withLock {
            let time = String(format: "%2d:%02d", Int(Date().timeIntervalSince(began)) / 60, Int(Date().timeIntervalSince(began)) % 60)
            switch e {
            case .stage(let s, let n, let all):
                if json { return put(News(stage: s.rawValue, number: n, of: all)) }
                close(); shown = -10; print("\(time) [\(n)/\(all)] \(s.title)")
            case .progress(let p):
                if json { return put(News(progress: p)) }
                let percent = Int(p * 100)
                if terminal { print("\r        \(percent)%", terminator: ""); open = true } else if percent >= shown + 10 { shown = percent; print("        \(percent)%") }
            case .note(let t):
                if json { return put(News(note: t)) }
                close(); shown = -10; print("\(time)       \(t)")
            }
            fflush(stdout)
        }
    }
}
