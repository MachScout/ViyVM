import Foundation
import ViyProtocol

extension Checkup {
    /// Everything `viy doctor` looks at, in the order in which it is shown.
    public static func all(_ home: Home, _ mac: MacReadings) -> [Check] {
        // What lies in the folder is not known while its disk is away. The usual folder is made when it is needed.
        func inFolder(_ name: String, _ look: @escaping @Sendable () throws -> [Finding]) -> Check {
            Check(name) { home.url == Home.defaultURL.standardizedFileURL || FileManager.default.fileExists(atPath: home.url.path) ? try look() : [Finding(name, .unknown, "\(home.url.path) is not there.")] }
        }
        return [Check("mac") { [hardware(try mac.hardware())] },
         Check("folder") { folders(home, mac.volume) },
         inFolder("space") { space(home, mac.volume) },
         Check("app") { app(try mac.program()) },
         Check("command") { [command(try mac.program(), mac.environment["PATH"] ?? "")] },
         Check("places") { [places(home, try mac.machines())] },
         inFolder("leftovers") { leftovers(home, mac.stoppedBuilds()) },
         inFolder("images") { images(home) },
         inFolder("accounts") { [try accounts(home, mac.accounts)] },
         Check("sleep") { [sleep(try mac.power())] },
         Check("lock") { [lock(try mac.screenLock(), try mac.power(), mac.screenSaver())] },
         Check("swift") { [swift(try mac.swift())] },
         Check("tests") { [tests(mac.installed(), mac.environment)] },
         Check("agents") { agents(try mac.program(), mac.environment, mac.user) }]
    }

    static func gb(_ n: Int) -> String { n < 10_000_000_000 ? String(format: "%.1f GB", Double(n) / 1e9) : "\(n / 1_000_000_000) GB" }
    /// Names for a sentence; a long list is cut.
    static func some(_ names: [String]) -> String { names.count > 6 ? names.prefix(5).joined(separator: ", ") + " and \(names.count - 5) more" : names.joined(separator: ", ") }
    static func older(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedAscending }
    /// For a command that a person copies.
    static func quoted(_ path: String) -> String { path.unicodeScalars.contains { " '\"$&();*?\\".unicodeScalars.contains($0) } ? ShellWord.quoted(path) : path }

    // MARK: The Mac and its disks

    static func hardware(_ h: MacReadings.Hardware) -> Finding {
        let what = "\(h.chip), macOS \(h.macOS)"
        if !h.appleSilicon { return Finding("mac", .problem, "\(what). ViyVM needs Apple silicon.", "Use a Mac with an M chip.") }
        if older(h.macOS, than: "15") { return Finding("mac", .problem, "\(what). ViyVM needs macOS 15 or later.", "Update macOS in System Settings → General → Software Update.") }
        if !h.canRunVMs { return Finding("mac", .problem, "\(what). It can't run VMs, as a VM can't itself.", "Use a real Mac: macOS does not run in a VM of a VM.") }
        if older(h.macOS, than: "26") { return Finding("mac", .advice, "\(what). Everything works but network control, which needs macOS 26.", "Update macOS if you need viy start --net.") }
        return Finding("mac", .fine, "\(what).")
    }

    static func folders(_ home: Home, _ volume: (URL) -> MacReadings.Volume?) -> [Finding] {
        let main = home.url.path, choose = "choose another folder: viy config home <folder>"
        let first: Finding = switch look(home.url, volume) {
        case .good: Finding("folder", .fine, "Images and VMs are in \(main).")
        case .missing where home.url == Home.defaultURL.standardizedFileURL: Finding("folder", .fine, "\(main) will be made with the first image.")
        case .missing: Finding("folder", .problem, "\(main), the folder with images and VMs, is not there.", isAway(home.url) ? "Connect its disk, or \(choose)" : "Make the folder, or \(choose)")
        case .format(let f): Finding("folder", .problem, "\(main) is on a disk with the format \(f). VMs need APFS.", "Choose a folder on an APFS disk: viy config home <folder>")
        case .readOnly: Finding("folder", .problem, "ViyVM may not write into \(main).", "Give yourself the right to write there, or \(choose)")
        case .closed(let e): Finding("folder", .problem, e.message, e.hint)
        }
        return [first] + home.folders.compactMap { f in
            let off = "viy config folders remove \(quoted(f.path))"
            return switch look(f, volume) {
            case .good: nil
            case .missing: Finding("folder", .advice, "\(f.path) is not there now, so its VMs can't be used\(home.away().first { $0.folder == f }.map { $0.names.isEmpty ? "" : ": \(some($0.names))" } ?? "").", "Connect its disk, or take the folder off the list: \(off)")
            case .format(let x): Finding("folder", .problem, "\(f.path) is on a disk with the format \(x). VMs need APFS.", "Take it off the list: \(off)")
            case .readOnly: Finding("folder", .problem, "ViyVM may not write into \(f.path).", "Give yourself the right to write there, or take it off the list: \(off)")
            case .closed(let e): Finding("folder", .problem, e.message, e.hint)
            }
        }
    }
    /// On a disk that is not connected: `/Volumes/Name` is not there.
    private static func isAway(_ f: URL) -> Bool { f.path.hasPrefix("/Volumes/") && !FileManager.default.fileExists(atPath: f.pathComponents.prefix(3).joined(separator: "/")) }
    private enum Look { case good, missing, readOnly, format(String), closed(ViyError) }
    private static func look(_ f: URL, _ volume: (URL) -> MacReadings.Volume?) -> Look {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: f.path, isDirectory: &directory), directory.boolValue, let v = volume(f) else { return .missing }
        if v.format != "apfs" { return .format(v.format) }
        do { try Home(url: f).checkAccess { throw $0 } } catch { return .closed(error as! ViyError) }
        return FileManager.default.isWritableFile(atPath: f.path) ? .good : .readOnly
    }

    /// What the first image takes at most: the file of macOS and the machine while it is built.
    static let firstImage = 70_000_000_000, building = 40_000_000_000
    /// Below this ViyVM.app warns too: running VMs grow.
    static let low = 20_000_000_000, nothing = 5_000_000_000

    static func space(_ home: Home, _ volume: (URL) -> MacReadings.Volume?) -> [Finding] {
        var url = home.url
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url = url.deletingLastPathComponent() }
        guard let main = volume(url) else { return [Finding("space", .unknown, "The free space for \(home.url.path) could not be read.")] }
        let have = !home.names(.images).isEmpty, free = "\(gb(main.free)) are free for images and VMs"
        // Files of macOS are only needed to build more images.
        let files = ipsw(home), way = files > 1_000_000_000 ? "Free some space. The macOS files in \(home.url.appending(path: "ipsw").path) take \(gb(files)) and are only needed for building images" : "Free some space, or keep the VMs on another disk: viy config home <folder>"
        let first: Finding = if main.free < nothing { Finding("space", .problem, "\(free). VMs that run get errors when the disk is full.", way) }
            else if !have, main.free < building { Finding("space", .problem, "\(free). That is too little to build an image, which takes about 70 GB.", way) }
            else if !have, main.free < firstImage { Finding("space", .advice, "\(free). The first image may take 70 GB while it is built.", way) }
            else if have, main.free < low { Finding("space", .advice, "\(free). VMs grow while they run, and get errors when the disk is full.", way) }
            else if have, main.free < building { Finding("space", .fine, "\(free). Building one more image takes at least 40 GB.") }
            else { Finding("space", .fine, "\(free).") }
        var seen: Set<Int32> = [main.id]
        return [first] + home.folders.compactMap { f in
            guard let v = volume(f), seen.insert(v.id).inserted, v.free < low else { return nil }
            return Finding("space", v.free < nothing ? .problem : .advice, "\(gb(v.free)) are free in \(f.path). VMs grow while they run, and get errors when the disk is full.", "Free some space there, or move a VM to another folder: viy move <vm> --to <folder>")
        }
    }
    private static func ipsw(_ home: Home) -> Int {
        let root = home.url.appending(path: "ipsw")
        return (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).reduce(0) { $0 + Home.room($1) }
    }

    // MARK: The program

    /// The path to give to others: a folder of a build and the temporary place of an application that was not moved are none.
    private static func lasting(_ p: MacReadings.Program) -> String {
        p.app == nil || p.app!.path.contains("/AppTranslocation/") ? "/Applications/ViyVM.app/Contents/Helpers/viy" : quoted(p.command.path)
    }

    static func app(_ p: MacReadings.Program) -> [Finding] {
        let place = p.app ?? p.command.deletingLastPathComponent(), anew = "Install ViyVM.app again from https://github.com/MachScout/ViyVM/releases"
        if place.path.contains("/AppTranslocation/") {
            return [Finding("app", .problem, "macOS runs ViyVM.app from a temporary place, because it was not moved after unpacking. Paths of viy stop working there.", "Quit it, move ViyVM.app to /Applications in Finder, and open it there.")]
        }
        if let d = p.damage { return [Finding("app", .problem, "\(place.path) was changed after it was signed: \(d)", anew)] }
        if !p.missing.isEmpty { return [Finding("app", .problem, "\(place.path) is not whole. Missing: \(p.missing.joined(separator: ", ")).", p.app == nil ? "Build everything with scripts/build.sh." : anew)] }
        if !p.mayRunVMs { return [Finding("app", .problem, "This viy is not signed with the right to run VMs.", p.app == nil ? "Build it with scripts/build.sh." : anew)] }
        return [Finding("app", .fine, "ViyVM \(viyVersion) in \(place.path).")]
    }

    /// What the word `viy` starts in Terminal.
    static func command(_ p: MacReadings.Program, _ path: String) -> Finding {
        guard let found = first("viy", path) else {
            if let dead = path.split(separator: ":").map({ URL(filePath: String($0)).appending(path: "viy") }).first(where: { (try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path)) != nil }) {
                let to = (try? FileManager.default.destinationOfSymbolicLink(atPath: dead.path)) ?? ""
                return Finding("command", .problem, "\(dead.path) points to \(to), which is not there. ViyVM.app was moved or deleted.", "Make the link anew: sudo ln -sf \(lasting(p)) \(quoted(dead.path))")
            }
            return Finding("command", .advice, "Terminal does not find viy by its name.", "Make a link: sudo mkdir -p /usr/local/bin && sudo ln -sf \(lasting(p)) /usr/local/bin/viy")
        }
        if p.app == nil { return Finding("command", .fine, "Terminal finds viy at \(found.path); this one is of a build.") }
        guard same(found, p.command) else { return Finding("command", .advice, "In Terminal viy is another copy than this one: \(found.resolvingSymlinksInPath().path).", "Keep one of them, or call this one by its path: \(quoted(p.command.path))") }
        return Finding("command", .fine, "Terminal finds viy at \(found.path).")
    }
    static func first(_ name: String, _ path: String) -> URL? {
        path.split(separator: ":").map { URL(filePath: String($0)).appending(path: name) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    private static func same(_ a: URL, _ b: URL) -> Bool { a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }

    // MARK: VMs and images

    private static func bundles(_ home: Home, _ kind: Home.Kind) -> [VMBundle] { home.names(kind).compactMap { try? home.open(kind, $0) } }
    private static func runs(_ vm: VMBundle) -> Bool { VMLock.isHeld(vm.url) && RunRecord.read(vm.url).map { !$0.state.isOff } == true }

    /// `machines` also counts VMs of other programs and of macOS that is being installed. Which of them have Linux can't be seen from outside:
    /// the Claude application alone runs one all the time.
    static func places(_ home: Home, _ machines: Int) -> Finding {
        let own = bundles(home, .vms).filter(runs).map(\.name), all = max(machines, own.count)
        let who = own.isEmpty ? "none of them from this folder" : "among them \(some(own))"
        if own.count >= 2 { return Finding("places", .advice, "\(all) VMs run now, \(who). macOS allows two macOS VMs at a time, so no other can start.", "Stop one first: viy stop \(own[0])") }
        if all >= 2 {
            return Finding("places", .advice, "\(all) VMs run now, \(who). macOS allows two macOS VMs at a time; those with Linux, such as the one of the Claude application, don't count.",
                           "When viy start finds no place, stop one in the program that runs it\(own.first.map { ", or: viy stop \($0)" } ?? ".")")
        }
        return Finding("places", .fine, all == 0 ? "Two VMs can run at a time, and none runs now." : "One VM runs now\(own.first.map { ", \($0)" } ?? " in another program"), and one more can start.")
    }

    static func leftovers(_ home: Home, _ builds: [MacReadings.Build]) -> [Finding] {
        var out: [Finding] = []
        for b in builds {
            out.append(Finding("leftovers", .advice, "The build of \(b.name) has stopped half-way.", "Go on: \(b.command) \(b.name) --continue. Give it up: \(b.command) \(b.name) --discard"))
        }
        let vms = bundles(home, .vms)
        for vm in vms where runs(vm) {
            // A runner that is only starting has no socket yet. And while a VM is copied its lock is held too, but its old runner is gone.
            guard let r = RunRecord.read(vm.url), r.state != .starting, kill(r.pid, 0) == 0, let socket = try? home.socketURL(vm.name), !listens(socket) else { continue }
            out.append(Finding("leftovers", .problem, "\(vm.name) runs, but nobody can reach it: its socket \(socket.path) is gone.", "Shut macOS down in its window, or end it like a power cut: kill \(r.pid)"))
        }
        let ended = vms.filter { home.state($0.name).state == .failed }.map(\.name)
        if !ended.isEmpty { out.append(Finding("leftovers", .advice, "The last run of \(some(ended)) ended with an error.", "See why: viy state \(ended[0]). A new start takes it away.")) }
        let tests = vms.filter { $0.meta.testOwner.map { !$0.isAlive } == true }.map(\.name)
        if !tests.isEmpty { out.append(Finding("leftovers", .advice, "Tests that were killed left \(some(tests)).", "The next tests delete them, or do it now: viy delete \(tests[0])")) }
        let halves = (home.places + [home.folder(.images)]).flatMap(half)
        if !halves.isEmpty { out.append(Finding("leftovers", .advice, "\(halves.count == 1 ? "A copy" : "\(halves.count) copies") or deletion that was interrupted still takes \(gb(halves.reduce(0) { $0 + Home.room(of: $1) })) in \(some(Set(halves.map { $0.deletingLastPathComponent().path }).sorted())).", "The next viy clone into that folder removes it.")) }
        let images = home.folder(.images), pulls = Home.brokenPulls(images)
        if !pulls.isEmpty { out.append(Finding("leftovers", .advice, "\(pulls.count == 1 ? "A pull of an image was interrupted and still takes" : "\(pulls.count) pulls of images were interrupted and still take") \(gb(pulls.reduce(0) { $0 + Home.room(of: $1) })) in \(images.path).", "The same viy image pull goes on with it. The next pull of any image removes what nobody went on with for a week.")) }
        return out.isEmpty ? [Finding("leftovers", .fine, "Nothing is left of builds, copies and runs that were interrupted.")] : out
    }
    /// Connects and leaves again; the runner takes no notice.
    private static func listens(_ socket: URL) -> Bool { do { return try UnixSocket.connect(socket.path) != nil } catch { return true } }
    private static func half(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { ($0.hasPrefix(".partial-") || $0.hasPrefix(".deleted-")) && UUID(uuidString: String($0.dropFirst(9))) != nil }
            .map { folder.appending(path: $0) }.filter { !VMLock.isHeld($0) }
    }

    static func images(_ home: Home) -> [Finding] {
        var out: [Finding] = []
        for kind in [Home.Kind.images, .vms] {
            let broken = home.names(kind).filter { (try? home.open(kind, $0)) == nil }
            if !broken.isEmpty { out.append(Finding("images", .problem, "\(kind == .images ? "These images" : "These VMs") can't be read: \(some(broken)).", "See why: viy list")) }
        }
        let twice = home.unusable().filter { $0.state == VMSummary.nameTaken }
        for t in twice { out.append(Finding("images", .problem, "Two VMs are called \(t.name); the one in \(t.folder ?? "") can't be used.", "Rename its folder, or delete the other VM.")) }
        // Those that ViyTest prepared are made anew by it.
        let all = bundles(home, .images).filter { $0.meta.prepared == nil }
        if all.isEmpty { return out + (home.names(.images).isEmpty ? [Finding("images", .advice, "There is no image yet, and VMs are copies of images.", "Build one: viy image build sequoia --ipsw 15.6.1 --accessibility --accept-license")] : []) }

        let old = all.filter { $0.meta.toolsVersion.map { older($0, than: viyVersion) } == true }.map(\.name)
        if !old.isEmpty { out.append(Finding("images", .advice, "The guest tools are older than ViyVM \(viyVersion) in \(some(old)).", "Start a copy, run viy tools update <vm>, stop it, and make a new image of it: viy image make <vm> <name>")) }
        let shut = all.filter { $0.meta.accessibility == false }.map(\.name)
        if !shut.isEmpty { out.append(Finding("images", .advice, "Elements can't be read or clicked by name in VMs from \(some(shut)): the guest tools have no Accessibility there.", "For test machines build an image with it: viy image build <name> --ipsw <version> --accessibility --accept-license")) }
        let bare = all.filter { $0.meta.toolsVersion == nil }.map(\.name)
        if !bare.isEmpty { out.append(Finding("images", .unknown, "Guest tools have never answered in \(some(bare)).", "Without them agents and tests see only pictures. Start a copy to find out: viy start <vm> --wait")) }
        let silent = all.filter { $0.meta.toolsVersion != nil && $0.meta.accessibility == nil }.map(\.name)
        if !silent.isEmpty { out.append(Finding("images", .unknown, "It is not written down whether the guest tools have Accessibility in \(some(silent)).", "Start a copy and ask: viy state <vm>. An image that is made of that copy will know it.")) }
        if out.isEmpty { out.append(Finding("images", .fine, "\(all.count == 1 ? "One image" : "\(all.count) images") with Accessibility and guest tools of this version.")) }
        return out
    }

    /// Looks only at names, as copies of the images would be typed.
    static func accounts(_ home: Home, _ names: () throws -> [String: Set<String>]) throws -> Finding {
        let all = bundles(home, .images).filter { $0.meta.prepared == nil }
        if all.isEmpty { return Finding("accounts", .fine, "There is no image yet that needs an account.") }
        let known: [String: Set<String>]
        do { known = try names() } catch let e as ViyError { return Finding("accounts", .unknown, "The names of the accounts can't be read: \(e.message)", e.hint) }
        let missing = all.filter { image in
            var meta = image.meta; meta.origin = nil
            // The first that exists is the one that would be typed. Old entries don't name their fields.
            guard let fields = MacAccount.names(vm: image.name, meta).lazy.compactMap({ known[$0] }).first else { return true }
            return !fields.isEmpty && !fields.contains("password")
        }.map(\.name)
        if missing.isEmpty { return Finding("accounts", .fine, "The password of the user is saved for every image.") }
        return Finding("accounts", .advice, "No password is saved for the user of \(some(missing)). macOS asks for it in System Settings, for example for viy grant.",
                       "viy credentials set macos:\(missing[0]) --field login --field password" + (missing.count > 1 ? ", or once for all images with the same user: viy credentials set macos --field login --field password" : ""))
    }

    // MARK: A Mac that runs tests with nobody at it

    static func sleep(_ p: MacReadings.Power) -> Finding {
        guard let minutes = p.sleep else { return Finding("sleep", .unknown, "macOS does not say when this Mac sleeps.") }
        if minutes == 0 { return Finding("sleep", .fine, "This Mac does not sleep by itself.") }
        return Finding("sleep", .advice, "This Mac may sleep after \(minutes) min without a person, and VMs and tests stand still then.", "For one run: caffeinate -i <command>. For a Mac that only runs tests: sudo pmset -a sleep 0")
    }

    static func lock(_ lock: MacReadings.Lock, _ p: MacReadings.Power, _ saver: Int) -> Finding {
        let way = "For one run: caffeinate -d <command>. For a Mac that only runs tests: System Settings → Lock Screen"
        if lock == .now { return Finding("lock", .advice, "The screen is locked. A saved VM can't go on until somebody unlocks it.", way) }
        guard case .after = lock else { return Finding("lock", .fine, "The screen does not lock by itself.") }
        let ways = [p.displaySleep.map { $0 * 60 }, saver].compactMap { $0 }.filter { $0 > 0 }
        guard let first = ways.min() else { return p.displaySleep == nil ? Finding("lock", .unknown, "macOS does not say when the display goes off.") : Finding("lock", .fine, "The display stays on, so the screen does not lock by itself.") }
        return Finding("lock", .advice, "The screen may lock when nobody is at this Mac for \(max(1, first / 60)) min. A saved VM can't go on then.", way)
    }

    // MARK: ViyTest and agents

    /// The version of Swift in Package.swift.
    static let swiftNeeded = "6.2"

    static func swift(_ said: String?) -> Finding {
        let install = "Install Xcode from the App Store, or the command line tools: xcode-select --install"
        guard let said else { return Finding("swift", .advice, "There is no Swift on this Mac. Only UI tests with ViyTest need it.", install) }
        guard let v = said.firstMatch(of: /Swift version (\d+(?:\.\d+)*)/).map({ String($0.1) }) else { return Finding("swift", .unknown, "swift does not say its version.") }
        if older(v, than: swiftNeeded) { return Finding("swift", .advice, "Swift \(v) is too old for UI tests with ViyTest, which need \(swiftNeeded).", "Update Xcode or the command line tools.") }
        return Finding("swift", .fine, "Swift \(v) for UI tests with ViyTest.")
    }

    /// `ViyTest` takes the application that macOS knows, which may be an old copy.
    static func tests(_ known: MacReadings.Installed?, _ environment: [String: String]) -> Finding {
        let named = environment["VIY_APP"].flatMap { $0.isEmpty ? nil : URL(filePath: $0) }
        guard let i = named.map(MacReadings.installed) ?? known else { return Finding("tests", .advice, "macOS does not know where ViyVM.app is, so ViyTest would not find it.", "Move it to /Applications and open it once, or say where it is in VIY_APP.") }
        func major(_ v: String) -> [Substring] { v.split(separator: ".").prefix(2).map { $0 } }
        guard let v = i.version, FileManager.default.fileExists(atPath: i.app.appending(path: "Contents/Helpers/viy").path) else {
            return Finding("tests", named == nil ? .advice : .problem, "ViyTest would use \(i.app.path), which is no whole ViyVM.app.", named == nil ? "Delete it, or name the right one in VIY_APP." : "Correct VIY_APP.")
        }
        if major(v) != major(viyVersion) { return Finding("tests", .advice, "ViyTest would use \(i.app.path) with the version \(v), and this is \(viyVersion).", "Delete the copy you don't need, or name the right one in VIY_APP.") }
        return Finding("tests", .fine, "ViyTest would use \(i.app.path).")
    }

    static func agents(_ p: MacReadings.Program, _ environment: [String: String], _ user: URL) -> [Finding] {
        func folder(_ variable: String, _ usual: URL) -> URL { environment[variable].flatMap { $0.isEmpty ? nil : URL(filePath: $0) } ?? usual }
        let mine = lasting(p)
        let claude = folder("CLAUDE_CONFIG_DIR", user).appending(path: ".claude.json"), codex = folder("CODEX_HOME", user.appending(path: ".codex")).appending(path: "config.toml")
        var out: [Finding] = []
        if FileManager.default.fileExists(atPath: claude.path) {
            let add = "claude mcp add --scope user viy -- \(mine) mcp"
            if let entries = (try? Data(contentsOf: claude)).flatMap(AgentEntry.claude) {
                out += agent("Claude Code", entries, p, environment, add: add) { $0.inProject ? "In the folder of that project: claude mcp remove viy; then for all projects: \(add)" : "claude mcp remove --scope user viy && \(add)" }
            } else { out.append(Finding("agents", .unknown, "The configuration of Claude Code can't be read.")) }
        }
        if FileManager.default.fileExists(atPath: codex.path) {
            let add = "codex mcp add viy -- \(mine) mcp"
            if let text = try? String(contentsOf: codex, encoding: .utf8) {
                out += agent("Codex", AgentEntry.codex(text), p, environment, add: add) { _ in "codex mcp remove viy && \(add)" }
            } else { out.append(Finding("agents", .unknown, "The configuration of Codex can't be read.")) }
        }
        return out.isEmpty ? [Finding("agents", .fine, "There is no Claude Code or Codex on this Mac to connect.")] : out
    }

    private static func agent(_ who: String, _ entries: [AgentEntry], _ p: MacReadings.Program, _ environment: [String: String], add: String, _ anew: (AgentEntry) -> String) -> [Finding] {
        if entries.isEmpty { return [Finding("agents", .advice, "\(who) does not know the tools of ViyVM.", "On a Mac for tests: \(add)")] }
        var out: [Finding] = []
        for e in entries {
            let place = e.inProject ? " in one of its projects" : "", f: Finding
            if let c = e.command {
                let program = c.contains("/") ? URL(filePath: (c as NSString).expandingTildeInPath) : first(c, environment["PATH"] ?? "")
                if program.map({ FileManager.default.isExecutableFile(atPath: $0.path) }) != true { f = Finding("agents", .problem, "\(who)\(place) starts viy as \(c), and there is no such program.", anew(e)) }
                else if !e.arguments.contains("mcp") { f = Finding("agents", .problem, "\(who)\(place) starts viy without the word mcp, so it gets no tools.", anew(e)) }
                else if p.app == nil { f = Finding("agents", .fine, "\(who)\(place) starts \(c); this viy is of a build.") }
                else if !same(program!, p.command) { f = Finding("agents", .advice, "\(who)\(place) uses another copy of viy than this one: \(c)", "If that is not on purpose: \(anew(e))") }
                else { f = Finding("agents", .fine, "\(who)\(place) starts this viy.") }
            } else { f = Finding("agents", .unknown, "\(who)\(place) has an entry viy that names no program.") }
            if !out.contains(f) { out.append(f) }
        }
        return out
    }
}
