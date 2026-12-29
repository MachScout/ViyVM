import AppKit
import Observation
import Synchronization
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// All VMs and images, read again all the time: agents and the terminal change them too.
@MainActor @Observable final class Machines {
    struct Problem: Identifiable { let id = UUID(); var title, text: String }

    private(set) var list: [Machine] = []
    private(set) var images: [ImageItem] = []
    private(set) var builds: [BuildItem] = []
    /// The folder with VMs is not there, for example because its disk is not connected.
    private(set) var missing: URL?
    /// It is there, but macOS or its permissions do not let ViyVM read it.
    private(set) var closed: URL?
    private(set) var loaded = false
    /// Folders for machines, the main one first.
    private(set) var places: [Place] = []
    /// Files that go to another disk now, which takes minutes.
    private(set) var transfer: Transfer?
    @ObservationIgnored private var cancelled: Flag?
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var shown = 0
    var problem: Problem?
    /// A VM that did not shut down when asked.
    var stubborn: (name: String, why: String)?
    var strange: StrangeShares?

    init() {}
    /// Made-up content, for drawing the views in tests.
    init(list: [Machine], images: [ImageItem], builds: [BuildItem] = [], places: [Place] = [], transfer: Transfer? = nil) { self.list = list; self.images = images; self.builds = builds; self.places = places; self.transfer = transfer; loaded = true }

    static let limit = 2
    var running: Int { list.count(where: \.runs) }
    /// Installing macOS takes a place too, though its machine is not in the list yet.
    var taken: Int { running + builds.count { b in b.takesPlace && !list.contains { $0.runs && $0.name == Builder.vmName(b.name) } } }
    var full: Bool { taken >= Self.limit }
    var homeIsBusy: Bool { running > 0 || builds.contains(where: \.runs) }

    func watch() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(NSApplication.shared.isActive ? 1 : 1.5))
        }
    }

    func refresh() async {
        asked += 1
        let mine = asked, now = await Self.read()
        // Two can go on at once, and the older look must not come last.
        guard mine > shown else { return }
        shown = mine
        if now.missing != missing { missing = now.missing }
        if now.closed != closed { closed = now.closed }
        if now.list != list { list = now.list }
        if now.images != images { images = now.images }
        if now.builds != builds { builds = now.builds }
        if now.places != places { places = now.places }
        loaded = true
    }

    struct Snapshot: Sendable { var list: [Machine] = [], images: [ImageItem] = [], builds: [BuildItem] = [], places: [Place] = [], missing: URL?, closed: URL? }

    nonisolated static func read(_ home: Home = .current()) async -> Snapshot {
        guard FileManager.default.fileExists(atPath: home.url.path) || home.url == Home.defaultURL else { return Snapshot(missing: home.url) }
        do { try await blocking { try Home(url: home.url).checkAccess { _ in } } } catch { return Snapshot(closed: home.url) }
        try? await blocking { try home.learnShares() }
        let all = (try? await blocking { home.list() }) ?? []
        var out = Snapshot(images: all.filter { $0.kind == "image" && $0.error == nil }.map { ImageItem(name: $0.name, os: $0.os, udid: $0.udid, savedAt: $0.savedAt) })
        let gone = home.away().map(\.folder)
        out.places = home.places.enumerated().map { i, f in Place(url: f, main: i == 0, connected: !gone.contains(f)) }
        out.builds = (try? await blocking { home.builds().map(BuildItem.init) }) ?? []
        let free = Dictionary((home.places + [home.url]).compactMap { p in Home.freeSpace(p).map { (p.path, $0) } }) { a, _ in a }
        out.list = await withTaskGroup(of: (Int, Machine).self) { group in
            for (i, s) in all.filter({ $0.kind == "vm" }).enumerated() {
                group.addTask {
                    var m = Machine(s)
                    m.lowSpace = free[s.folder ?? home.url.path].map { $0 < Machine.enoughSpace } ?? false
                    if m.runs, let status = try? await blocking({ try VMClient(home: home, vm: s.name, clientId: "app").call("vm.state", ["brief": true], timeout: 3).result.decode() as VMStatus }) {
                        m.windowShown = status.windowShown ?? false; m.personInControl = status.personInControl ?? false; m.busy = (status.idle ?? 0) < 60; m.network = status.network; m.updating = status.updating != nil
                    }
                    return (i, m)
                }
            }
            var found: [(Int, Machine)] = []
            for await x in group { found.append(x) }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
        for b in out.builds where b.machine && !out.list.contains(where: { $0.name == b.name }) { out.list.append(Machine(b)) }
        return out
    }

    // MARK: Actions. Each one is also a command of `viy`.

    private func run(_ title: String, _ job: @escaping @Sendable (Home) throws -> Void) async -> Bool { await run(title, asking: job) != nil }

    /// Nil when it failed, and the person was told why.
    private func run<T: Sendable>(_ title: String, asking job: @escaping @Sendable (Home) throws -> T) async -> T? {
        let home = Home.current()
        defer { Task { await refresh() } }
        do { return try await blocking { try job(home) } } catch is CancellationError { return nil } catch {
            problem = Problem(title: title, text: Self.text(error))
            return nil
        }
    }
    nonisolated static func text(_ error: any Error) -> String { let e = error as? ViyError; return [e?.message ?? error.localizedDescription, e?.hint].compactMap { $0 }.joined(separator: "\n") }

    private func ask(_ name: String, _ method: String, _ title: String) async {
        _ = await run(title) { try VMClient(home: $0, vm: name, clientId: "app").call(method) }
    }

    /// One request to the runner of a VM as the person at the Mac, on a connection of its own.
    nonisolated static func request(_ name: String, _ method: String, _ params: JSONValue = .object([:]), timeout: Double = 30) async throws -> JSONValue {
        guard case .object(var all) = params else { throw ViyError(.badRequest, "The parameters have to be an object.") }
        all["person"] = .bool(true)
        let home = Home.current(), sent = JSONValue.object(all)
        return try await blocking { try VMClient(home: home, vm: name, clientId: "app").call(method, sent, timeout: timeout).result }
    }

    func start(_ name: String, tools: Bool = false, fresh: Bool = false, network: Bool = false, window: Bool = false) async {
        if let i = list.firstIndex(where: { $0.name == name }) { list[i].state = .starting }
        let opening = await run(tr("Couldn't start “%1”", name), asking: { home -> [SharedFolder] in
            // Asked before the start, so that the runner is not started only to refuse.
            let new = try home.strangeShares(home.open(.vms, name))
            if new.isEmpty { try home.start(name, executable: Programs.viy, readOnlyDisks: tools ? [Programs.guestToolsDisk] : [], showWindow: window || tools, fresh: fresh, network: network) }
            return new
        }) ?? []
        if !opening.isEmpty { strange = StrangeShares(name: name, folders: opening, tools: tools, fresh: fresh, network: network, window: window) }
    }

    /// Shared folders that a VM came with. A person agrees to them or takes them off, and then it starts.
    struct StrangeShares: Sendable { var name: String, folders: [SharedFolder], tools, fresh, network, window: Bool }

    func answer(_ s: StrangeShares, share: Bool) async {
        let title = tr("Couldn't start “%1”", s.name)
        let done = await run(title) { home in
            // Exactly what was shown: the file of the VM may have changed since.
            guard try home.strangeShares(home.open(.vms, s.name)) == s.folders else { throw ViyError(.shareNotAllowed, tr("The shared folders of the machine have changed meanwhile. Start it again to see them.")) }
            if share { try home.allow(s.folders) } else { try home.configure(s.name) { v in v.shares.removeAll { s.folders.contains($0) } } }
        }
        if done { await start(s.name, tools: s.tools, fresh: s.fresh, network: s.network, window: s.window) }
    }
    func show(_ name: String) async { await ask(name, "vm.show", tr("Couldn't show the screen of “%1”", name)) }
    func hide(_ name: String) async { await ask(name, "vm.hide", tr("Couldn't hide the screen of “%1”", name)) }
    func showEvents(_ name: String) async { await ask(name, "vm.show_events", tr("Couldn't show the log of “%1”", name)) }

    func setNetwork(_ name: String, _ f: (inout NetworkChange) -> Void) async {
        var c = NetworkChange()
        f(&c)
        do { _ = try await Self.request(name, "vm.net_set", JSONValue(encoding: c)) } catch { problem = Problem(title: tr("Couldn't change the network of “%1”", name), text: Self.text(error)) }
        await refresh()
    }

    func stop(_ name: String, force: Bool = false) async {
        let home = Home.current()
        do { try await blocking { try home.stop(name, force: force, person: true) } } catch {
            let e = error as? ViyError
            if force { problem = Problem(title: tr("Couldn't stop “%1”", name), text: e?.message ?? "\(error)") } else { stubborn = (name, e?.message ?? "\(error)") }
        }
        await refresh()
    }

    func pause(_ name: String, _ on: Bool) async {
        _ = await run(on ? tr("Couldn't pause “%1”", name) : tr("“%1” did not go on", name)) { try $0.pause(name, on, person: true) }
        await refresh()
    }

    func save(_ name: String) async {
        if let i = list.firstIndex(where: { $0.name == name }) { list[i].state = .saving }
        _ = await run(tr("Couldn't save the state of “%1”", name)) { try $0.stop(name, save: true, person: true) }
        await refresh()
    }

    func create(_ name: String, from source: String, identity: IdentityChoice = .automatic, fullCopy: Bool = false, state: Bool = true, start: Bool, in place: URL? = nil, settings: VMSettings? = nil) async -> Bool {
        let title = tr("Couldn't create “%1”", name)
        guard fullCopy || isFar(source, place) else {
            guard await run(title, { try $0.clone(source, to: name, identity: identity, fullCopy: fullCopy, state: state, in: place); try Self.apply(settings, to: name, $0) }) else { return false }
            if start { Task { await self.start(name) } }
            return true
        }
        return carry(Transfer(name: name, source: source, moving: false), title, { try $0.clone(source, to: name, identity: identity, fullCopy: fullCopy, state: state, in: place, progress: $1); try Self.apply(settings, to: name, $0) }) { if start { await self.start(name) } }
    }

    /// Only what the form for a new machine asks.
    private nonisolated static func apply(_ s: VMSettings?, to name: String, _ home: Home) throws {
        if let s { try home.configure(name) { $0.cpus = s.cpus; $0.memory = s.memory; $0.display = s.display } }
    }

    func move(_ name: String, to place: URL) async -> Bool {
        let title = tr("Couldn't move “%1”", name)
        guard isFar(name, place) else { return await run(title) { try $0.move(name, to: place) } }
        return carry(Transfer(name: name, source: name, moving: true), title) { try $0.move(name, to: place, progress: $1) }
    }

    /// Whether files would go to another disk: then they are copied in full.
    func isFar(_ source: String, _ place: URL?) -> Bool {
        let home = Home.current()
        guard let from = try? home.find(source).url else { return false }
        return !Home.sameDisk(from, place.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? home.url)
    }

    /// The window stays free meanwhile: this goes on by itself, one at a time. True when it has begun.
    private func carry(_ t: Transfer, _ title: String, _ job: @escaping @Sendable (Home, @escaping CopyProgress) throws -> Void, then: @escaping @MainActor () async -> Void = {}) -> Bool {
        guard transfer == nil else { problem = Problem(title: title, text: tr("Another machine is being copied. Wait until that is done.")); return false }
        let flag = Flag()
        transfer = t; cancelled = flag
        Task {
            let done = await run(title) { home in
                try job(home) { share in Task { @MainActor in if self.transfer != nil { self.transfer?.share = share } }; return !flag.isSet }
            }
            transfer = nil; cancelled = nil
            if done { await then() }
        }
        return true
    }
    func cancelTransfer() { cancelled?.set() }

    func addFolder() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = tr("A folder for machines, on an APFS disk"); panel.prompt = tr("Add")
        guard await panel.begin() == .OK, let url = panel.url else { return }
        _ = await run(tr("Couldn't add the folder")) { _ in try Home.add(folder: url) }
        await refresh()
    }
    func configure(_ name: String, _ s: VMSettings, discardState: Bool) async -> Bool { await run(tr("Couldn't change the settings of “%1”", name)) { try $0.configure(name, discardState: discardState) { $0 = s } } }
    func growDisk(_ name: String, toGB gb: Int, discardState: Bool) async -> Bool { await run(tr("Couldn't make the disk of “%1” bigger", name)) { try $0.growDisk(name, toGB: gb, discardState: discardState) } }
    func takeBackDisk(_ name: String) async -> Bool { await run(tr("Couldn't put back the disk of “%1”", name)) { try $0.takeBackDisk(name) } }

    func removeFolder(_ url: URL) async { _ = await run(tr("Couldn't remove the folder from the list")) { _ in try Home.remove(folder: url) }; await refresh() }
    func makeImage(_ name: String, from vm: String, state: Bool = true) async -> Bool { await run(tr("Couldn't create the image “%1”", name)) { try $0.makeImage(vm, name: name, state: state) } }
    func delete(_ kind: Home.Kind, _ name: String) async { _ = await run(tr("Couldn't delete “%1”", name)) { try $0.delete(kind, name) } }

    func build(_ name: String, _ arguments: [String], machine: Bool = false) async -> Bool { await run(machine ? tr("Couldn't create “%1”", name) : tr("Couldn't begin the build “%1”", name)) { try $0.startBuild(name, arguments, machine: machine) } }
    /// A build that goes on now rules this machine; stopping or copying it would break the build.
    func isBuilding(_ name: String) -> Bool { builds.contains { $0.runs && Builder.vmName($0.name) == name } }
    func stopBuild(_ name: String) async { _ = await run(tr("Couldn't stop the build “%1”", name)) { try $0.stopBuild(name) } }
    /// Through `viy`: only it may touch the accounts in the Keychain.
    func discardBuild(_ name: String) async {
        _ = await run(tr("Couldn't discard the build “%1”", name)) { _ in
            let p = Process(), said = Pipe()
            p.executableURL = Programs.viy; p.arguments = ["image", "build", name, "--discard"]; p.standardError = said; p.standardOutput = FileHandle.nullDevice
            try p.run()
            let text = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
            if p.terminationStatus != 0 { throw ViyError(.internalError, text.replacing("viy: ", with: "")) }
        }
    }

    func updateTools(_ name: String) async -> Bool {
        await run(tr("Couldn't update the guest tools in “%1”", name)) {
            try VMClient(home: $0, vm: name, clientId: "app").call("vm.update_tools", .object(["path": .string(Programs.guestTools.path), "person": .bool(true)]), timeout: 240)
        }
    }

    func details(_ name: String) async -> VMStatus? {
        let home = Home.current()
        return try? await blocking { try VMClient(home: home, vm: name, clientId: "app").call("vm.state", timeout: 6).result.decode() }
    }

    func chooseHome() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = tr("The folder with images and virtual machines"); panel.prompt = tr("Choose")
        guard await panel.begin() == .OK, let url = panel.url else { return }
        do { try Home.save(url) } catch { problem = Problem(title: tr("Couldn't remember the folder"), text: error.localizedDescription) }
        await refresh()
    }
}

/// A folder for machines.
struct Place: Identifiable, Hashable, Sendable {
    var url: URL
    var main = false, connected = true
    var id: String { url.path }
    var words: String { main ? tr("Main folder") : (url.path as NSString).abbreviatingWithTildeInPath }
}

struct Transfer: Equatable { var name, source: String; var moving: Bool; var share = 0.0 }

/// Set by one thread and looked at by another.
final class Flag: Sendable {
    private let on = Atomic(false)
    var isSet: Bool { on.load(ordering: .relaxed) }
    func set() { on.store(true, ordering: .relaxed) }
}
