import ArgumentParser
import Foundation
import ViyImageBuilder
import ViyCore
import ViyRunner
import ViyProtocol

@main struct Viy: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "viy", abstract: "macOS virtual machines for testing and agents.", discussion: guide, version: viyVersion,
        // Not in the list of commands: only programs of ViyVM call them.
        subcommands: [Run.self, TestMachineCommand.self],
        // The help writes "MACHINE SUBCOMMANDS".
        groupedSubcommands: [
            CommandGroup(name: "Machine", subcommands: [List.self, Create.self, Clone.self, Start.self, Pause.self, Resume.self, Stop.self, Save.self, Delete.self, SetCommand.self, Move.self, ImageCommand.self, UpdateCommand.self, Tools.self]),
            CommandGroup(name: "Screen and event", subcommands: [State.self, IP.self, Changes.self, Elements.self, Events.self, Wait.self, Screenshot.self, Record.self, Show.self, Hide.self]),
            CommandGroup(name: "Input and system", subcommands: [Input.self, Act.self, Exec.self, Copy.self, CredentialsCommand.self, TypeCredential.self, Grant.self, ConditionsCommand.self, Net.self, SystemCommand.self]),
            CommandGroup(name: "Xcode", subcommands: [DebugCommand.self]),
            CommandGroup(name: "Test", subcommands: [TestCommand.self, MakeTestCommand.self]),
            CommandGroup(name: "Agent", subcommands: [MCPCommand.self, PolicyCommand.self, JournalCommand.self, UsageCommand.self]),
            CommandGroup(name: "Setup", subcommands: [DoctorCommand.self, Config.self, MacsCommand.self, RegistryCommand.self]),
        ])

    /// What the instructions of the MCP server teach, for those who work from a shell.
    static let guide = """
        Usual way: list, clone an image, start --wait, work, stop, delete.

        In scripts:
        - Don't pause with sleep. A click by element waits by itself until the element can be clicked:
            viy input vm click "Save" --role Button
          Anything else is waited for with viy wait, which ends with 3 when it did not come:
            viy wait vm --window TextEdit --still --timeout 20
        - No list, grep and coordinates before a click or viy act: name the element by --role, --name, --id or --value, in a table with --row. \
        To look, viy elements takes the same options.
        - Put everything up to the point where you have to look into one viy input vm --actions '[…]'; clicks by element \
        and {"action":"wait","for":{"kind":"still"}} go in there too.
        - Of an error the last line says what went wrong and what to do; lists come before it. With --json the answer and the error are JSON.

        Agents do better with the tools of viy mcp: see viy mcp --help.
        """

    /// They do without the folder with the VMs, or say themselves what is wrong with it.
    static let withoutHome: Set = ["config", "credentials", "doctor", "macs", "mcp", "registry"]

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        // Into a file or a pipe too each line goes at once. A script or an agent reads there how far a long command is.
        setvbuf(stdout, nil, _IOLBF, 0)
        let json = CommandLine.arguments.contains("--json")
        do {
            var command = try parseAsRoot()
            if let status = try FarCommands.run(command, Array(CommandLine.arguments.dropFirst())) { Foundation.exit(status) }
            if !withoutHome.contains(CommandLine.arguments.dropFirst().first ?? "") { _ = try Common.openHome() }
            try command.run()
        } catch let e as ViyError {
            if json { Output.json(["error": e], to: .standardError) } else { FileHandle.standardError.write(Data(Failure.text(e).utf8)) }
            Foundation.exit(1)
        } catch {
            guard !json, let text = Failure.badWords(error) else { exit(withError: error) }
            FileHandle.standardError.write(Data(text.utf8))
            Foundation.exit(ExitCode.validationFailure.rawValue)
        }
    }
}

enum Output {
    static func json(_ value: some Encodable, to handle: FileHandle = .standardOutput) {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        handle.write(((try? e.encode(value)) ?? Data()) + Data("\n".utf8))
    }
}

struct Common: ParsableArguments {
    @Flag(help: "Print JSON.") var json = false
    @Option(help: "Do it on another Mac, one of: viy macs") var mac: String?
    var home: Home { .current() }
    /// viytest looks for these words, to tell them at once.
    static let waits = "viy waits for that."
    /// The same when macOS lets this program read it, and the reason when it does not. While macOS asks, this says so and waits.
    static func openHome() throws -> Home {
        let home = Home.current()
        try home.checkAccess { e in FileHandle.standardError.write(Data("\(e.message) \(e.hint ?? "") \(waits)\n".utf8)) }
        // As early as possible: what comes later is asked about. Without the list a start says what is wrong.
        try? home.learnShares()
        return home
    }
    func openHome() throws -> Home { try Self.openHome() }
    /// For commands with files of this Mac, which run here also when the VM is on another one. All others run over there: see `FarCommands`.
    func client(_ vm: String) throws -> VMClient {
        if let there = try FarCommands.mac(self) { return try VMClient(mac: there, vm: vm) }
        return try VMClient(home: home, vm: vm)
    }

    func done(_ text: String) { json ? Output.json(["ok": true]) : print(text) }
    /// Before a wait that may be in vain. Not an error: a person may have installed them.
    func tellAboutTools(_ vm: String) {
        guard let b = try? home.open(.vms, vm), !b.meta.hasTools else { return }
        FileHandle.standardError.write(Data("\(Home.unknownTools(vm))\nWaiting for them now, at most 4 minutes.\n".utf8))
    }
    /// On standard error, so that a script which reads the answer is not disturbed.
    /// Not to a program: it would only fill its log. The note then waits for a person.
    func accountNote(_ vm: String, _ once: (String, Home) -> String? = { AccountNote.once($0, $1) }) -> String? { json ? nil : once(vm, home) }
    func tellAboutAccount(_ vm: String) { if let t = accountNote(vm) { tell(t) } }
    func tell(_ note: String) { if !json { FileHandle.standardError.write(Data((note + "\n").utf8)) } }
}

struct List: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show images and VMs.")
    @OptionGroup var common: Common

    func run() throws {
        let home = common.home, rows = home.list() + home.builds().compactMap { b in
            // VMs into which macOS is being installed.
            b.record.options.machine.map {
                var s = VMSummary(name: b.name, kind: "vm", state: b.runs ? "installing" : "unfinished", folder: $0.folder?.path, error: b.runs ? nil : b.record.error)
                s.stage = b.record.stage?.rawValue; s.progress = b.runs ? b.record.progress : nil
                return s
            }
        }
        if common.json { return Output.json(rows) }
        if rows.isEmpty { return print("Nothing in \(home.url.path)") }
        func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: max(n, s.count + 2), withPad: " ", startingAt: 0) }
        print(pad("NAME", 28) + pad("KIND", 8) + pad("STATE", 14) + pad("UDID", 28) + pad("TOOLS", 11) + "FROM")
        for r in rows {
            print(pad(r.name, 28) + pad(r.kind, 8) + pad(r.state, 14) + pad(r.udid ?? "-", 28) + pad(r.tools?.rawValue ?? "-", 11) + (r.origin ?? "-"))
            if let stage = r.stage.flatMap(BuildStage.init(rawValue:)) { print("    \(stage.title)" + (r.progress.map { ", \(Int($0 * 100))%" } ?? "")) }
            if let e = r.error { print("    \(e.message.split(separator: "\n").first ?? "")") }
        }
    }
}

struct Clone: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Make a VM from an image or a stopped VM.",
        discussion: """
        Clones of an old hardware model (v1) keep the ECID, so the provisioning UDID stays the same and they can run \
        together. macOS then reports one serial number and one Hardware UUID for all of them, so MDM and license \
        services see one Mac. Clones of a new model get a new ECID.

        The copy of a saved VM goes on from the same moment. It keeps the ECID and the network address, so of the original \
        and all such copies only one can run at a time. With --no-state the copy boots and runs beside the others.
        """)
    @Argument(help: "Image or VM to copy.") var source: String
    @Argument(help: "Name of the new VM.") var name: String
    @Flag(help: "Give the clone a new ECID.") var newIdentity = false
    @Flag(help: "Keep the ECID.") var keepIdentity = false
    @Option(help: "Give the clone this ECID, for example 0x1122334455667788.") var ecid: String?
    @Flag(help: "Copy the files when the volume can't clone them.") var fullCopy = false
    @Flag(help: "Leave out the saved state: the copy boots, as after a power cut.") var noState = false
    @Option(help: "Folder for the new VM, one of: viy config folders. On another disk the copy is a full one.") var folder: String?
    @OptionGroup var common: Common

    func validate() throws {
        if [newIdentity, keepIdentity, ecid != nil].filter({ $0 }).count > 1 {
            throw ValidationError("Use only one of --new-identity, --keep-identity and --ecid.")
        }
    }

    func run() throws {
        let identity: IdentityChoice = if let ecid { .ecid(try MachineIdentity.parseECID(ecid)) } else if newIdentity { .new } else if keepIdentity { .keep } else { .automatic }
        try common.home.clone(source, to: name, identity: identity, fullCopy: fullCopy, state: !noState, in: folder.map { URL(fileURLWithPath: $0) }, progress: percent("Copying"))
        common.done("Created \(name)"); common.tellAboutAccount(name)
        if let twin = common.home.runningTwin(name) { FileHandle.standardError.write(Data("\"\(twin)\" is running from the same saved state, so \(name) can go on only when that one is off. To run both: viy start \(name) --fresh, which boots.\n".utf8)) }
    }
}

/// For copies that take minutes: how far it is, when a person looks.
func percent(_ word: String) -> CopyProgress? {
    guard isatty(STDERR_FILENO) == 1 else { return nil }
    return { share in FileHandle.standardError.write(Data("\r\(word): \(Int(share * 100)) %  \(share >= 0.999 ? "\r\u{1B}[K" : "")".utf8)); return true }
}

struct Move: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Move a stopped VM to another folder.",
        discussion: "Its saved state goes along. On the same disk this is instant; to another disk the files are copied and compared before the old ones are deleted.")
    @Argument var vm: String
    @Option(help: "One of the folders of: viy config folders") var to: String
    @OptionGroup var common: Common
    func run() throws { try common.home.move(vm, to: URL(fileURLWithPath: to), progress: percent("Moving")); common.done("Moved \(vm)") }
}

struct Start: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Start a VM in the background. A saved one goes on from where it was.",
        discussion: """
        --share <name>:<folder> gives the VM a folder of this Mac for this run only. It is there in /Volumes/My Shared Files/<name>, for reading \
        unless :rw is added. Neither the settings of the VM nor the list of viy config shares change. Everything after the first colon is the \
        folder, so it may have colons itself; put a / after one whose name ends in :rw. A saved state can't go on with it, and the VM can't be \
        saved while it has it.
          viy start vm --wait --share src:~/Projects/app --share out:/tmp/results:rw
        """)
    @Argument var vm: String
    @Flag(help: "Wait until the user's session and the guest tools are ready; with --recovery until its screen is there.") var wait = false
    @Flag(help: "Show the VM's window, for watching or, with its switch, for control.") var window = false
    @Option(name: .customLong("disk"), help: "Raw disk image to attach read-only; may be repeated.") var disks: [String] = []
    @Flag(help: "Forget the saved state and boot, as after a power cut. Beside another copy of the same saved VM it gets a network address of its own, and a new ECID where the hardware model needs one.") var fresh = false
    @Flag(help: "Take its network under control, for the commands of: viy net") var net = false
    @Option(help: "Folder of this Mac for this run only: <name>:<folder>, or <name>:<folder>:rw for writing too. May be repeated.") var share: [String] = []
    @Flag(help: "Start macOS Recovery instead of macOS. There are no guest tools in it: use screenshots, coordinates and waits for a text. The next start is a usual one.") var recovery = false
    @Option(help: "JSON file with user and password: the account a freshly installed macOS 27 creates at its first start.") var firstBootAccount: String?
    @OptionGroup var common: Common
    func validate() throws {
        if recovery, firstBootAccount != nil { throw ValidationError("Use either --recovery or --first-boot-account.") }
    }
    func run() throws {
        guard let me = Bundle.main.executableURL else { throw ViyError(.internalError, "Can't find the viy program.") }
        let shares = try share.map(SharedFolder.init(forRun:))
        // Told before a process is made for it. That one looks again.
        try common.home.check(forRun: shares, besides: common.home.open(.vms, vm).meta.extras?.shares ?? [])
        if wait, !recovery { common.tellAboutTools(vm) }
        try common.home.start(vm, executable: me.resolvingSymlinksInPath(), readOnlyDisks: disks.map { URL(fileURLWithPath: $0) }, firstBoot: firstBootAccount.map { .file(URL(fileURLWithPath: $0)) }, showWindow: window, fresh: fresh, network: net, shares: shares, recovery: recovery, waitForGuest: wait)
        common.done(recovery ? "Started \(vm) into macOS Recovery" : "Started \(vm)"); common.tellAboutAccount(vm)
    }
}

struct Pause: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Hold a running VM where it is.",
        discussion: "It keeps its memory on this Mac and its place among the two VMs that may run, and goes on in a moment with: viy resume. To free both, use viy save.")
    @Argument var vm: String
    @OptionGroup var common: Common
    func run() throws { try common.home.pause(vm); common.done("Paused \(vm)") }
}

struct Resume: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Let a paused VM go on, and put its clock right.", discussion: "A saved VM is off; it goes on with: viy start")
    @Argument var vm: String
    @OptionGroup var common: Common
    func run() throws { try common.home.pause(vm, false); common.done("Resumed \(vm)") }
}

struct Stop: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Shut a VM down.")
    @Argument var vm: String
    @Flag(help: "Switch off at once; unsaved work is lost.") var force = false
    @OptionGroup var common: Common
    func run() throws { try common.home.stop(vm, force: force); common.done("Stopped \(vm)") }
}

struct Save: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Save a VM with everything that is open in it, and switch it off.",
        discussion: "The next start goes on from there in seconds. The file takes up to as much room as the VM has memory, and works only on this Mac.")
    @Argument var vm: String
    @OptionGroup var common: Common
    func run() throws { try common.home.stop(vm, save: true); common.done("Saved \(vm)") }
}

struct Delete: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Delete a stopped VM for good. Images are not touched.")
    @Argument var vm: String
    @OptionGroup var common: Common
    func run() throws {
        // A damaged VM can be deleted too; then nobody knows its account.
        let home = common.home, names = (try? home.open(.vms, vm).meta).map { MacAccount.names(vm: vm, $0) } ?? []
        try home.deleteVM(vm); common.done("Deleted \(vm)")
        if let t = AccountUse.afterDeleting(vm, names: names, home) { common.tell(t) }
    }
}

struct State: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show what a VM is doing, with the windows that can be seen.")
    @Argument var vm: String
    @Flag(help: "Also windows that are covered, minimized or hidden.") var all = false
    @OptionGroup var common: Common
    func run() throws {
        let home = common.home
        _ = try home.open(.vms, vm)
        let (state, error) = home.state(vm)
        guard !state.isOff else {
            if common.json { return Output.json(VMSummary(name: vm, kind: "vm", state: state.rawValue, error: error)) }
            return print(state.rawValue + (error.map { "\n\($0.message)" } ?? ""))
        }
        let status: VMStatus = try VMClient(home: home, vm: vm).call("vm.state", ["all": all, "address": true]).result.decode()
        if common.json { return Output.json(status) }
        status.lines.forEach { print($0) }
    }
}

struct IP: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show the IP address of a running VM.",
        discussion: """
        Prints only the IPv4 address. When nobody can tell it for certain, that is the error address_unknown, never an old address.
          viy start vm && ssh me@$(viy ip vm --wait 60)
        The guest tools know it. While they don't answer, or in a VM without them, it is the address that this Mac has given the VM since its \
        start; a line on standard error says so, and with --json source is "leases" instead of "guest_tools".
        The address is in the network of the VMs on one Mac. Other computers don't reach it, also not with --mac.
        """)
    @Argument var vm: String
    @Option(help: "Wait up to this many seconds until there is an address; at most 600.") var wait: Double = 0
    @OptionGroup var common: Common
    func run() throws {
        let request = AddressRequest(wait: wait)
        try request.check()
        let a: VMAddress = try VMClient(home: common.home, vm: vm).call("vm.ip", request, timeout: wait + 15).result.decode()
        if common.json { return Output.json(a) }
        print(a.ip)
        if a.source == .leases { FileHandle.standardError.write(Data("viy: this Mac gave the VM this address; the guest tools don't answer.\n".utf8)) }
    }
}

struct Changes: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show what is different on the screen since the last time.",
        discussion: "The first call shows what is there now. Windows are compared in every VM; what is inside the front ones needs Accessibility.")
    @Argument var vm: String
    @Option(help: "Wait this many seconds for something to change, and then until it is over.") var wait: Double = 0
    @Option(help: "Each name has a last time of its own.") var observer = "cli"
    @OptionGroup var common: Common
    func run() throws {
        let c: ScreenChanges = try VMClient(home: common.home, vm: vm).call("vm.changes", ChangesRequest(observer: observer, wait: wait), timeout: wait + 30).result.decode()
        if common.json { return Output.json(c) }
        c.lines.forEach { print($0) }
    }
}

struct Record: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Record the VM's screen into a film on this Mac.", subcommands: [Begin.self, End.self])
    struct Begin: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "start", abstract: "Start recording. The VM's window may be hidden.")
        @Argument var vm: String
        @Argument(help: "New .mov or .mp4 file; without it one in the folder recordings of ViyVM.") var file: String?
        @Option(help: "Pictures a second, 1 to 60.") var fps: Int?
        @Option(help: "Stop by itself after this many seconds; an hour without it.") var maxSeconds: Double?
        @OptionGroup var common: Common
        func run() throws {
            let r = RecordingRequest(path: file.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).path }, fps: fps, maxSeconds: maxSeconds)
            let info: RecordingInfo = try common.client(vm).call("vm.record_start", r).result.decode()
            if common.json { return Output.json(info) }
            print("Recording into \(info.path)")
        }
    }
    struct End: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "stop", abstract: "End the recording.")
        @Argument var vm: String
        @OptionGroup var common: Common
        func run() throws {
            let info: RecordingInfo = try common.client(vm).call("vm.record_stop", timeout: 60).result.decode()
            if common.json { return Output.json(info) }
            print("\(info.path): \(info.seconds) s, \((info.bytes ?? 0) / 1024) KB")
        }
    }
}

struct Screenshot: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Save the VM's screen as PNG.")
    @Argument var vm: String
    @Argument(help: "PNG file to write.") var file: String
    @Option(help: "Part of the screen: x,y,width,height.") var region: String?
    @Option(help: "Id of a window, as printed by: viy state") var window: String?
    @Option(help: "Shrink to this width.") var maxWidth: Int?
    @Flag(help: "Every pixel of a Retina screen: two for a point.") var full = false
    @OptionGroup var common: Common
    func run() throws {
        var request = ScreenshotRequest(maxWidth: maxWidth, full: full ? true : nil)
        if let region {
            let n = region.split(separator: ",").compactMap { Double($0) }
            guard n.count == 4 else { throw ViyError(.badRequest, "Give the region as x,y,width,height.") }
            request.region = Rect(x: n[0], y: n[1], width: n[2], height: n[3])
        }
        let client = try common.client(vm)
        if let window {
            guard region == nil else { throw ViyError(.badRequest, "Use either --window or --region.") }
            request.region = try (client.call("vm.state", ["all": true]).result.decode() as VMStatus).region(ofWindow: window)
        }
        let (result, data) = try client.call("vm.screenshot", request)
        guard let data else { throw ViyError(.captureFailed, "The runner sent no picture.") }
        do { try data.write(to: URL(fileURLWithPath: file)) } catch { throw ViyError(.badRequest, "Can't write \(file): \(error.localizedDescription)") }
        if common.json { return Output.json(result) }
        let info: ScreenshotInfo = try result.decode()
        print("\(file): \(info.width)×\(info.height)")
        if let age = info.frozen { print(FrozenPictures.warning(age)) }
    }
}

struct Input: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Send mouse and keyboard input.",
        discussion: """
        Examples:
          viy input vm click 100 200          viy input vm key cmd+space
          viy input vm type "Hello"           viy input vm scroll 500 400 down 5
          viy input vm drag 10 10 300 300     viy input vm double --id row-3
          viy input vm click "Save"           viy input vm click "Save" --role Button
          viy input vm paste "Grüße, 世界"       viy input vm choose-file "~/rules.json"
          viy input vm click "Delete" --row "curl"

        click, double, right and move with an element wait up to 5 seconds until it is there, enabled, at rest and not covered, \
        so they need no pause before them. If several fit, none is clicked and the answer lists them. This needs Accessibility in the VM.

        type presses the keys of the keyboard layout that is active in the VM, or of the US one when its guest tools can't tell. \
        macOS may correct what is typed, such as the first letter: viy conditions <vm> --no-text-corrections. paste enters any text at once and gives the clipboard of the VM back what \
        it held. choose-file gives a path in the VM to the open or save panel on the screen.

        Several actions go into one --actions. "wait" there takes a condition as "for", like viy wait --conditions:
          viy input vm --actions '[
            {"action":"click","element":{"name":"Open…","role":"Button"}},
            {"action":"wait","for":{"kind":"still"}}]'
        """)
    @Argument var vm: String
    @Argument(help: "click, double, right, move, drag, scroll, key, type, paste or choose-file, with its values.") var words: [String] = []
    @OptionGroup var options: TargetOptions
    @Option(help: "JSON list of actions, or - to read it from standard input.") var actions: String?
    @OptionGroup var common: Common

    func parsed() throws -> [InputAction] {
        if let actions {
            guard words.isEmpty, try options.target() == nil else { throw ViyError(.badRequest, "Use either words and options of an element, or --actions.") }
            let data = actions == "-" ? FileHandle.standardInput.readDataToEndOfFile() : Data(actions.utf8)
            do { return try JSONDecoder().decode([InputAction].self, from: data) } catch { throw ViyError(.badRequest, "Bad actions: \(error)") }
        }
        let usage = ViyError(.badRequest, "Can't read the input \"\(words.joined(separator: " "))\".", hint: "See: viy input --help")
        guard let verb = words.first else { throw usage }
        let rest = Array(words.dropFirst()), n = rest.compactMap { Double($0) }
        if let target = try element(verb, rest) {
            switch verb {
            case "click": return [.clickElement(target)]
            case "double": return [.clickElement(target, count: 2)]
            case "right": return [.clickElement(target, button: .right)]
            default: return [.moveTo(target)]
            }
        }
        switch (verb, rest.count) {
        case ("click", 2) where n.count == 2: return [.click(x: n[0], y: n[1])]
        case ("double", 2) where n.count == 2: return [.click(x: n[0], y: n[1], count: 2)]
        case ("right", 2) where n.count == 2: return [.click(x: n[0], y: n[1], button: .right)]
        case ("move", 2) where n.count == 2: return [.move(x: n[0], y: n[1])]
        case ("drag", 4) where n.count == 4: return [.drag(x: n[0], y: n[1], toX: n[2], toY: n[3])]
        case ("scroll", 3...4):
            guard let x = Double(rest[0]), let y = Double(rest[1]), let d = InputAction.Direction(rawValue: rest[2]),
                  let amount = rest.count == 4 ? Int(rest[3]) : 5 else { throw usage }
            return [.scroll(x: x, y: y, direction: d, amount: amount)]
        case ("key", 1): return [.key(rest[0])]
        case ("type", 1): return [.type(rest[0])]
        case ("paste", 1): return [.paste(rest[0])]
        case ("choose-file", 1): return [.chooseFile(path: rest[0])]
        default: throw usage
        }
    }

    /// The element that a click or a move is for; nil when it goes to coordinates or is something else.
    private func element(_ verb: String, _ rest: [String]) throws -> ElementTarget? {
        guard ["click", "double", "right", "move"].contains(verb) else {
            guard try options.target() == nil else { throw ViyError(.badRequest, "\(verb) takes no element.", hint: ["type", "paste"].contains(verb) ? "Click it first, then \(verb)." : "Only click, double, right and move do.") }
            return nil
        }
        let plain = options.isEmpty
        // One number is a forgotten coordinate, not a name.
        if rest.count == 1, !plain || Double(rest[0]) == nil { return try options.target(rest[0]) }
        guard plain || rest.isEmpty else { throw ViyError(.badRequest, "Give either coordinates or an element.", hint: "Put a name of several words in quotes.") }
        return try options.target()
    }

    func run() throws {
        let list = try parsed()
        let r: InputResult = try VMClient(home: common.home, vm: vm).call("vm.input", ["actions": list], timeout: list.patience).result.decode()
        // Without steps to tell of, the answer stays as it always was.
        if common.json, r.steps != nil { return Output.json(r) }
        common.done((["Done"] + r.lines).joined(separator: "\n"))
    }
}

struct Events: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show what happened in the VM.")
    @Argument var vm: String
    @Option(help: "Cursor printed by an earlier call; only later events are shown.") var since: String?
    @Option(help: "At most this many.") var limit = 100
    @Option(name: .customLong("type"), help: "Only this type, for example window.opened; may be repeated.") var types: [String] = []
    @OptionGroup var common: Common
    func run() throws {
        let wanted = try types.map { t in
            guard let e = EventType(rawValue: t) else { throw ViyError(.badRequest, "Unknown event type \"\(t)\".", hint: "One of: " + EventType.allCases.map(\.rawValue).joined(separator: ", ")) }
            return e
        }
        let page: EventsPage = try VMClient(home: common.home, vm: vm)
            .call("vm.events", EventsRequest(since: since, limit: limit, types: wanted.isEmpty ? nil : wanted)).result.decode()
        if common.json { return Output.json(page) }
        for e in page.events {
            print(e.line)
        }
        if page.remaining > 0 { print("\(page.remaining) more") }
        print("cursor \(page.cursor)")
    }
}

struct Show: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Show the VM's window.")
    @Argument var vm: String
    @OptionGroup var common: Common
    func run() throws { try VMClient(home: common.home, vm: vm).call("vm.show"); common.done("Shown") }
}

struct Hide: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Hide the VM's window; the VM goes on.")
    @Argument var vm: String
    @OptionGroup var common: Common
    func run() throws { try VMClient(home: common.home, vm: vm).call("vm.hide"); common.done("Hidden") }
}

struct Config: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Settings of viy.", subcommands: [HomeFolder.self, Folders.self, Shares.self, Language.self, NewMachine.self])
    struct Folders: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "More folders for VMs, for example on another disk.", subcommands: [Show.self, Add.self, Remove.self], defaultSubcommand: Show.self)
        struct Show: ParsableCommand {
            static let configuration = CommandConfiguration(abstract: "Show the folders; the first one is the main one.")
            struct Row: Encodable { var folder: String; var main, connected: Bool }
            @OptionGroup var common: Common
            func run() throws {
                let home = common.home, gone = home.away().map(\.folder)
                let rows = home.places.enumerated().map { i, f in Row(folder: f.path, main: i == 0, connected: !gone.contains(f)) }
                common.json ? Output.json(rows) : rows.forEach { print($0.folder + ($0.main ? "  (main)" : "") + ($0.connected ? "" : "  (not connected)")) }
            }
        }
        struct Add: ParsableCommand {
            static let configuration = CommandConfiguration(abstract: "Add a folder. It has to be on an APFS disk.")
            @Argument var folder: String
            @OptionGroup var common: Common
            func run() throws { try Home.add(folder: URL(fileURLWithPath: folder)); common.done("Added \(folder)") }
        }
        struct Remove: ParsableCommand {
            static let configuration = CommandConfiguration(abstract: "Take a folder off the list. The files stay.")
            @Argument var folder: String
            @OptionGroup var common: Common
            func run() throws { try Home.remove(folder: URL(fileURLWithPath: folder)); common.done("Removed \(folder) from the list; its files stay") }
        }
    }
    struct Shares: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Folders of this Mac that VMs may have as shared folders.",
            discussion: """
            One list for all VMs, also for copies. Each VM gets only those that its settings name: viy set <vm> --share <folder>, which also puts \
            the folder on this list. A VM whose settings name another folder does not start.
            """, subcommands: [Show.self, Add.self, Remove.self], defaultSubcommand: Show.self)
        struct Show: ParsableCommand {
            static let configuration = CommandConfiguration(abstract: "Show the list. Folders inside of these are allowed too.")
            @OptionGroup var common: Common
            func run() throws {
                let all = try common.home.shareList().folders
                common.json ? Output.json(all) : all.forEach { print($0.path + ($0.writable ? "  (for writing too)" : "")) }
            }
        }
        struct Add: ParsableCommand {
            static let configuration = CommandConfiguration(abstract: "Let VMs have a folder.")
            @Argument(help: "<folder>, or <folder>:rw for writing too.") var folder: String
            @OptionGroup var common: Common
            func run() throws {
                let writable = folder.hasSuffix(":rw"), s = SharedFolder(URL(fileURLWithPath: writable ? String(folder.dropLast(3)) : folder), writable: writable, besides: [])
                try common.home.allow([s]); common.done("VMs may have \(s.path)\(writable ? ", for writing too" : "")")
            }
        }
        struct Remove: ParsableCommand {
            static let configuration = CommandConfiguration(abstract: "Take a folder off the list. VMs that name it don't start until it is back or taken out of their settings.")
            @Argument var folder: String
            @OptionGroup var common: Common
            func run() throws {
                let home = common.home, url = URL(fileURLWithPath: folder), real = SharedFolder(url, besides: []).path
                // One that is gone, or has become a link, is in the list as it was.
                let path = try home.shareList().folders.contains { $0.path == real } ? real : url.standardizedFileURL.path
                try home.disallow(path); common.done("Removed \(path) from the list")
            }
        }
    }
    struct HomeFolder: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "home", abstract: "Show or set the folder with images and VMs.")
        @Argument var path: String?
        @OptionGroup var common: Common
        func run() throws {
            if let path {
                var folder: ObjCBool = false
                let url = URL(fileURLWithPath: path)
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &folder), folder.boolValue else { throw ViyError(.badRequest, "No folder at \(url.path).") }
                try Home.save(url)
            }
            let home = common.home.url.path
            common.json ? Output.json(["home": home]) : print(home)
        }
    }
    struct NewMachine: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "new-vm", abstract: "Show or set what machines made from an IPSW get when nothing else is said.")
        @Option(help: "Number of CPUs.") var cpus: Int?
        @Option(help: "Memory in GB.") var memory: Int?
        @Option(help: "Size of the disk in GB.") var disk: Int?
        @Option(help: "Size of the screen, like 1440x900.") var display: String?
        @OptionGroup var common: Common
        func run() throws {
            var n = Preferences.read().newVM ?? NewVM()
            if cpus != nil || memory != nil || disk != nil || display != nil {
                n.cpus = cpus ?? n.cpus; n.memoryGB = memory ?? n.memoryGB; n.diskGB = disk ?? n.diskGB
                if let display { n.display = try ScreenSize(parsing: display) }
                try n.check()
                try Preferences.update { [n] in $0.newVM = n }
            }
            common.json ? Output.json(n) : print("CPUs \(n.cpus), memory \(n.memoryGB) GB, disk \(n.diskGB) GB, screen \(n.display)")
        }
    }
    struct Language: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show or set the language of ViyVM.app and of the windows of VMs: system, uk or en.")
        @Argument var language: Speech.Choice?
        @OptionGroup var common: Common
        func run() throws {
            if let language { try Speech.choose(language) }
            let now = Speech.shared.choice.rawValue
            common.json ? Output.json(["language": now]) : print(now)
        }
    }
}

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Run a VM in this process.", shouldDisplay: false)
    @Argument var vm: String
    @Option(name: .customLong("disk")) var disks: [String] = []
    @Option var firstBootAccount: String?
    @Flag var window = false
    @Flag var fresh = false
    @Flag var net = false
    @Option var share: [String] = []
    @Flag var recovery = false
    func run() throws {
        let home = Home.current()
        let options = StartOptions(readOnlyDisks: disks.map { URL(fileURLWithPath: $0) }, firstBootAccount: try firstBootAccount.map { try FirstBootAccount(file: URL(fileURLWithPath: $0)) }, showWindow: window, fresh: fresh, network: net,
                                   // As they were checked: a link that has come since then is refused, not followed.
                                   shares: try share.map(SharedFolder.parse), recovery: recovery)
        try MainActor.assumeIsolated { try Runner.run(vm, home: home, options: options) }
    }
}

extension Speech.Choice: ExpressibleByArgument {}
