import Foundation
import ViyProtocol

/// How a VM is connected to the network.
public enum NetworkMode: String, Codable, Sendable, CaseIterable {
    case usual
    /// As with `viy start --net`, at every start.
    case control
    case off
}

/// A folder of this Mac that the VM sees in /Volumes/My Shared Files.
public struct SharedFolder: Codable, Equatable, Hashable, Sendable {
    public var name, path: String
    public var writable: Bool
    public init(name: String, path: String, writable: Bool = false) { self.name = name; self.path = path; self.writable = writable }

    /// With a name that none of the others has.
    public init(_ url: URL, writable: Bool = false, besides others: [SharedFolder]) {
        // Where it really is: a link on the way could lead somewhere else tomorrow.
        // Of a folder that is not there the words stay as they are: taken as text, /tmp/none/../.. would become the whole disk. `path` of a URL
        // that was made from a relative path does just that.
        let given = url.baseURL.map { ($0.path as NSString).appendingPathComponent(url.relativePath) } ?? url.path
        let base = url.lastPathComponent, real = Self.real(given).map { URL(fileURLWithPath: $0).standardizedFileURL.path } ?? given, used = Set(others.map { $0.name.lowercased() })
        self.init(name: ([base] + (2...99).map { "\(base) \($0)" }).first { !used.contains($0.lowercased()) } ?? base, path: real, writable: writable)
    }
    func checkName() throws {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"), !name.contains(where: \.isNewline), name.utf8.count <= 255 else { throw ViyError(.badRequest, "A shared folder can't be called \"\(name)\".") }
    }
    public var isThere: Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue }

    private static func real(_ path: String) -> String? { realpath(path, nil).map { p in defer { free(p) }; return String(cString: p) } }
    /// A VM that may write into a folder above this one can put a link in its place, which leads anywhere.
    var leadsElsewhere: Bool { Self.real(path).map { URL(fileURLWithPath: $0).standardizedFileURL.path.compare(URL(fileURLWithPath: path).standardizedFileURL.path, options: .caseInsensitive) != .orderedSame } ?? false }
}

/// The part of the settings that `config.json` has no place for. What is not set is as it always was.
public struct VMExtras: Codable, Equatable, Sendable {
    public var retina, sound: Bool?
    public var network: NetworkMode?
    public var shares: [SharedFolder]?
    public init() {}
}

/// What can be changed in a VM that is switched off.
public struct VMSettings: Equatable, Sendable {
    public var cpus: Int
    /// In bytes: a VM of another program may have any amount.
    public var memory: UInt64
    /// In points. With `retina` it has twice as many pixels each way.
    public var display: ScreenSize
    public var retina, sound: Bool
    public var network: NetworkMode
    public var mac: String
    public var shares: [SharedFolder]

    public var memoryGB: Int { get { Int((Double(memory) / Double(1 << 30)).rounded()) } set { if newValue != memoryGB { memory = UInt64(max(0, newValue)) << 30 } } }

    public init(_ b: VMBundle) {
        let c = b.config, e = b.meta.extras ?? VMExtras()
        cpus = c.cpuCount; memory = c.memorySize; display = ScreenSize(c.display.width, c.display.height); mac = c.macAddress
        retina = e.retina ?? false; sound = e.sound ?? false; network = e.network ?? .usual; shares = e.shares ?? []
    }

    func apply(to b: inout VMBundle) {
        b.config.cpuCount = cpus; b.config.memorySize = memory; b.config.display = (display.width, display.height); b.config.macAddress = mac
        var e = VMExtras()
        e.retina = retina ? true : nil; e.sound = sound ? true : nil; e.network = network == .usual ? nil : network; e.shares = shares.isEmpty ? nil : shares
        b.meta.extras = e == VMExtras() ? nil : e
    }

    /// Smallest and biggest values here. macOS in the VM asks for the smallest ones.
    public static func cpuRange(_ b: VMBundle) -> ClosedRange<Int> { let low = max(1, b.config.raw["cpuCountMin"]?.int ?? 2); return low...max(low, NewVM.cpuLimit) }
    public static func memoryRange(_ b: VMBundle) -> ClosedRange<Int> {
        let least = UInt64(clamping: b.config.raw["memorySizeMin"]?.int ?? 4 << 30), low = max(1, Int((least + (1 << 30) - 1) >> 30))
        return low...max(low, NewVM.memoryLimitGB)
    }

    /// Only what changes is checked: a VM from a bigger Mac may have other values that do not fit here.
    func check(changing b: VMBundle) throws {
        let old = VMSettings(b), cpuRange = Self.cpuRange(b), memoryRange = Self.memoryRange(b)
        if cpus != old.cpus, !cpuRange.contains(cpus) { throw ViyError(.badRequest, "This VM can have \(cpuRange.lowerBound) to \(cpuRange.upperBound) CPUs on this Mac, not \(cpus).") }
        if memory != old.memory, !memoryRange.contains(memoryGB) { throw ViyError(.badRequest, "This VM can have \(memoryRange.lowerBound) to \(memoryRange.upperBound) GB of memory on this Mac, not \(memoryGB).") }
        if display != old.display { try display.check() }
        if retina, !old.retina || display != old.display, display.width > 3840 || display.height > 2160 { throw ViyError(.badRequest, "A Retina screen can be up to 3840x2160 points, not \(display).") }
        if network == .control, old.network != .control {
            guard #available(macOS 26, *) else { throw ViyError(.badRequest, "Network control needs macOS 26 or later on this Mac.") }
        }
        if mac != old.mac, mac.wholeMatch(of: /([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}/) == nil { throw ViyError(.badRequest, "\"\(mac)\" is not a MAC address.") }
        if shares != old.shares {
            guard Set(shares.map { $0.name.lowercased() }).count == shares.count else { throw ViyError(.badRequest, "Two shared folders have the same name.") }
            for s in shares where !old.shares.contains(s) {
                guard s.isThere else { throw ViyError(.badRequest, "There is no folder \(s.path).") }
                try s.checkName()
            }
        }
    }

    public static func needsDiscard(_ name: String) -> ViyError {
        ViyError(.badRequest, "\"\(name)\" has a saved state, which only fits the present settings.", hint: "Start it and shut it down, or forget the state: --discard-state")
    }
}

extension Home {
    /// Changes the settings of a VM that is switched off. A saved state fits only the old ones: it is given up only with `discardState`.
    @discardableResult
    public func configure(_ name: String, discardState: Bool = false, support: URL = defaultURL, _ change: (inout VMSettings) throws -> Void) throws -> VMBundle {
        let url = try open(.vms, name).url, lock = try VMLock(url, .exclusive)
        defer { lock.release() }
        // Read only now: before the lock somebody else could change it.
        var vm = try VMBundle(url: url), settings = VMSettings(vm)
        let old = settings
        try change(&settings)
        guard settings != old else { return vm }
        try settings.check(changing: vm)
        let added = settings.shares.filter { !old.shares.contains($0) }
        try check(shares: added, of: name, support: support)
        try Self.forgetState(&vm, discardState)
        // Whoever shares a folder with a VM here lets VMs have it. One that came with the VM is not in `added`.
        if !added.isEmpty { try allow(added, support: support) }
        settings.apply(to: &vm)
        try vm.save()
        return vm
    }

    /// Also right before a start: the folders may have changed since they were shared. A VM that can write where VMs lie could share any
    /// folder of this Mac with itself, and change the rules for agents.
    public func check(shares: [SharedFolder], of name: String?, support: URL = defaultURL) throws {
        try check(shares, of: name, support) { "viy set \(name ?? "<vm>") --unshare \(ShellWord.told($0.name))" }
    }

    func check(_ shares: [SharedFolder], of name: String?, _ support: URL, off: (SharedFolder) -> String) throws {
        for s in shares {
            guard s.isThere else { throw ViyError(.badRequest, "The shared folder \(s.path) is not there\(name.map { ", so \"\($0)\" can't start" } ?? "").", hint: "Connect its disk, or take it off: \(off(s))") }
            guard !s.leadsElsewhere else { throw ViyError(.badRequest, "The shared folder \(s.path) leads somewhere else through a link.", hint: "Look what has put the link there. Take the folder off, then share the right one: \(off(s))") }
            guard s.writable else { continue }
            let place = try HostPath(s.path), own = [url.appending(path: Self.policyName)] + Kind.allCases.map(folder) + [buildsFolder, url.appending(path: "run")] + folders + [support.appending(path: "settings.json"), XcodeProject.folder(support), ShareList.file(support)]
            for o in own {
                // A disk that is away holds nothing that could be changed now.
                guard let p = try? HostPath(o.path), p.isInside(place) || place.isInside(p) else { continue }
                throw ViyError(.badRequest, "\(s.path) can't be shared for writing: ViyVM keeps its own files in \(o.path), and the VM could change them.", hint: "Share a folder without them, or only for reading.")
            }
        }
    }

    static func forgetState(_ vm: inout VMBundle, _ may: Bool) throws {
        guard FileManager.default.fileExists(atPath: vm.savedState.path) else { return }
        guard may else { throw VMSettings.needsDiscard(vm.name) }
        try FileManager.default.removeItem(at: vm.savedState)
        vm.meta.network = nil
    }
}
