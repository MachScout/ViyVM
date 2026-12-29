import CoreGraphics
import CryptoKit
import Foundation
import ViyProtocol

/// In `viy.json` of an image whose copies go on from a saved desktop: what it was made from, so that it is known when it is out of date.
public struct ReadyMark: Codable, Equatable, Sendable {
    /// Name of the image that it stands for.
    public var image: String
    /// One image can have several ready ones, for example with and without network control. This tells them apart.
    public var use: String
    public var key: String
    /// Set for those that tests made for themselves: only these are deleted without asking.
    public var tests: Bool?
    public var usedAt: Date
    public init(image: String, use: String, key: String, tests: Bool = false, usedAt: Date = Date()) { self.image = image; self.use = use; self.key = key; self.tests = tests ? true : nil; self.usedAt = usedAt }

    /// Of the desktop that tests save for themselves. `image` is the one to copy: `base`, or what `prepared` made of it.
    /// ViyTest and viytest make the same one of the same image and conditions, so they share it.
    package static func ofTests(_ home: Home, _ image: String, base: String, prepared: String?, network: Bool, conditions: [String], version: String = viyVersion) throws -> ReadyMark {
        let use = [prepared.map { "prepared \($0)" }, network ? "network control" : nil].compactMap { $0 } + conditions
        return ReadyMark(image: base, use: use.joined(separator: ", "), key: try key(of: home.open(.images, image), network: network, conditions: conditions, version: version), tests: true)
    }
    /// What tests call the image with it.
    package func name(for image: String) -> String { "ready-\(image.prefix(40))-\(key.prefix(8))" }

    /// `use` of what `viy image ready` makes.
    public static func use(network: Bool) -> String { network ? "network control" : "" }

    /// Everything that a saved state rests on. macOS itself tells only "invalid argument" when something does not fit.
    /// `version` is that of the `viy` that runs the VMs: it decides about their devices. The guest tools are on the disk.
    public static func key(of source: VMBundle, network: Bool, conditions: [String] = [], version: String = viyVersion, mac: String = thisMac) throws -> String {
        var h = SHA256()
        func add(_ s: String) { h.update(data: Data("\(s.utf8.count):\(s)".utf8)) }
        // An image is never changed, only replaced. A new disk is another file, also when it has the same size and time.
        let disk = try FileManager.default.attributesOfItem(atPath: source.disk.path)
        for a in [FileAttributeKey.modificationDate, .size, .systemFileNumber] { add((disk[a] as? Date).map { "\($0.timeIntervalSince1970)" } ?? "\(disk[a] ?? "")") }
        h.update(data: try VMBundle.encoder.encode(source.config.raw)); h.update(data: try VMBundle.encoder.encode(source.meta.extras ?? VMExtras()))
        add(source.name); add(source.meta.macAccount ?? ""); add(source.meta.toolsVersion ?? "")
        add("\(network)"); add("\(conditions.count)"); conditions.forEach(add); add(version); add(mac)
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The build of macOS and the Mac itself: a state works only where it was saved. Images may lie on a disk that is carried around.
    public static let thisMac: String = {
        var size = 0, id = [UInt8](repeating: 0, count: 16), none = timespec()
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var build = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("kern.osversion", &build, &size, nil, 0)
        gethostuuid(&id, &none)
        return build.map { "\($0)" }.joined(separator: ",") + "/" + id.map { "\($0)" }.joined(separator: ",")
    }()
}

/// The screen of this Mac. While it is locked, macOS gives out no key for a saved state.
public enum MacScreen {
    public static var isLocked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true }
}

/// After the login macOS is busy for a while. A state saved then would begin with that work every time.
public enum Calm {
    /// The last look counts: the first one of `top` is about the time since the boot.
    public static let look = ["/usr/bin/top", "-l", "2", "-n", "0", "-s", "2"]

    /// Percent of the processors with nothing to do; nil when it can't be read.
    public static func idle(_ top: String) -> Double? {
        top.split(separator: "\n").last { $0.hasPrefix("CPU usage:") }.flatMap { $0.firstMatch(of: /([0-9.]+)% idle/) }.flatMap { Double($0.1) }
    }

    /// For an image: also Spotlight has nothing to do. It goes on for long with little, which the processors alone don't tell. Its share is the first line.
    public static func isAtRest(spotlightAndTop out: String) -> Bool {
        guard let first = out.split(separator: "\n").first, let spotlight = Double(first.trimmingCharacters(in: .whitespaces)), let idle = idle(out) else { return false }
        return spotlight < 5 && idle >= 90
    }

    /// Until two looks in a row find it at rest. False when that did not come; then the state is as good as it can be. macOS 27.3.1 needs 80 seconds after each login.
    public static func wait(limit: Double = 180, enough: Double = 90, _ idle: () throws -> Double?) rethrows -> Bool {
        let end = Date().addingTimeInterval(limit)
        var calm = 0
        repeat {
            calm = try idle().map { $0 >= enough } == true ? calm + 1 : 0
            if calm == 2 { return true }
        } while Date() < end
        return false
    }
}

extension Home {
    /// Enough for the memory of a VM? Asked before the minute that it takes to get there.
    public func checkRoomForState(of source: VMBundle) throws {
        guard let free = Self.freeSpace(folder(.images)), free < Int(clamping: source.config.memorySize) else { return }
        func gb(_ n: Int) -> String { String(format: "%.1f GB", Double(n) / 1e9) }
        throw ViyError(.badRequest, "The saved state can take up to \(gb(Int(clamping: source.config.memorySize))), and the disk has only \(gb(free)) free.")
    }

    /// Waits until a running VM is at rest. False when it did not come to rest.
    public func waitUntilCalm(_ vm: String) throws -> Bool {
        let client = try VMClient(home: self, vm: vm)
        return try Calm.wait { try Calm.idle((client.call("vm.exec", ExecRequest(command: Calm.look, timeout: 30), timeout: 50).result.decode() as ExecResult).output) }
    }

    /// Saves a running VM and makes an image of it, with its state. An older image of this name goes once the VM is saved.
    @discardableResult
    public func makeReady(_ vm: String, name: String, mark: ReadyMark) throws -> VMBundle {
        try stop(vm, save: true)
        if names(.images).contains(name) {
            guard try open(.images, name).meta.ready != nil else { throw ViyError(.vmExists, "\"\(name)\" already exists, and it is no ready image.", hint: "Choose another name.") }
            try delete(.images, name)
        }
        return try makeImage(vm, name: name, ready: mark)
    }

    /// Starts a VM that was saved. Its guest tools answer after 4 to 11 seconds, in two of a hundred cases after 16 and 22.
    /// Those that say nothing in `patience` seconds after it runs will not do so later: only switching it off helps then.
    public func goOn(_ name: String, executable: URL, network: Bool = false, patience: Double = 30) throws {
        // From a slow disk the memory comes back slowly.
        try start(name, executable: executable, network: network, timeout: 120)
        let vm = try bundleURL(.vms, name), end = Date().addingTimeInterval(patience)
        while Date() < end {
            if RunRecord.read(vm)?.state == .guestReady { return }
            if !VMLock.isHeld(vm) { throw state(name).error ?? ViyError(.vmFailed, "\"\(name)\" ended right after it had gone on.") }
            usleep(50_000)
        }
        throw ViyError(.guestNotConnected, "\"\(name)\" went on, but its guest tools did not answer in \(Int(patience)) seconds.", hint: "Switch it off and boot it: viy stop \(name) --force")
    }

    /// Among the ready images that tests made: the one that fits this mark, and those that nobody needs any more, with the reason.
    public func readyImages(for mark: ReadyMark, now: Date = Date(), days: Double = 14) -> (fits: String?, gone: [(name: String, why: String)]) {
        var fits: String?, gone: [(name: String, why: String)] = []
        let all = names(.images)
        for name in all {
            guard let b = try? open(.images, name), let m = b.meta.ready, m.tests == true else { continue }
            if m.image == mark.image, m.use == mark.use {
                if m.key == mark.key, b.savedAt != nil, fits == nil { fits = name } else { gone.append((name, "is out of date")) }
            } else if !all.contains(m.image) { gone.append((name, "was made from \(m.image), which is no longer there")) } else if now.timeIntervalSince(m.usedAt) > days * 86400 {
                gone.append((name, "was not used for \(Int(days)) days"))
            }
        }
        return (fits, gone)
    }

    /// Remembers that a ready image is in use. The hour spares its files.
    public func markUsed(_ image: String, now: Date = Date()) {
        guard var b = try? open(.images, image), let m = b.meta.ready, now.timeIntervalSince(m.usedAt) > 3600 else { return }
        b.meta.ready!.usedAt = now
        try? b.save()
    }
}
