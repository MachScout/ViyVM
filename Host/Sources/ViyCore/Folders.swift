import Foundation
import ViyProtocol

/// Folders with VMs besides the main one.
extension Home {
    /// All folders where VMs can be, the main one first.
    public var places: [URL] { [folder(.vms)] + folders }

    /// For programs started from here: they have to see the same folders.
    public var environment: [String: String] { ["VIY_HOME": url.path, "VIY_FOLDERS": folders.map(\.path).joined(separator: ":")] }

    /// Where a new VM or image goes. A name is used once in all folders, because everybody calls a VM only by its name.
    public func target(_ kind: Kind, _ name: String, in place: URL? = nil) throws -> URL {
        try Self.check(name: name)
        // Commands take either by its name alone, and one would be taken for the other.
        func isTaken(_ other: Kind) -> Bool { names(other).contains { $0.lowercased() == name.lowercased() } }
        guard kind == .vms else {
            if isTaken(.vms) { throw ViyError(.vmExists, "There is a VM called \"\(name)\".", hint: "Give the image another name.") }
            return folder(kind).appending(path: name)
        }
        if isTaken(.images) { throw ViyError(.vmExists, "There is an image called \"\(name)\".", hint: "Give the VM another name.") }
        let place = try place.map(known) ?? folder(.vms)
        guard !(names(.vms) + away().flatMap(\.names)).contains(where: { $0.lowercased() == name.lowercased() }) else { throw ViyError(.vmExists, "\"\(name)\" already exists.", hint: "Choose another name or delete it.") }
        if kind == .vms, isBeingMade(name) { throw ViyError(.vmExists, "\"\(name)\" is being created, or that has stopped half-way.", hint: "Go on: viy create \(name) --continue. Give it up: viy create \(name) --discard") }
        return place.appending(path: name)
    }

    /// A VM into which macOS is being installed has its name from the beginning.
    private func isBeingMade(_ name: String) -> Bool {
        struct Record: Decodable { struct Options: Decodable { struct Machine: Decodable {}; var machine: Machine? }; var options: Options }
        let all = (try? FileManager.default.contentsOfDirectory(atPath: buildsFolder.path)) ?? []
        guard let same = all.first(where: { $0.lowercased() == name.lowercased() }), let data = try? Data(contentsOf: buildsFolder.appending(path: "\(same)/build.json")) else { return false }
        return (try? JSONDecoder().decode(Record.self, from: data))?.options.machine != nil
    }

    /// One of `places`; the main one also by the path of the home.
    private func known(_ place: URL) throws -> URL {
        let path = place.asWritten.path
        if place.isSame(url) { return folder(.vms) }
        guard let found = places.first(where: { $0.isSame(place) }) else { throw ViyError(.badRequest, "\(path) is not a folder of VMs.", hint: "Add it first: viy config folders add <folder>") }
        guard found == folder(.vms) || FileManager.default.fileExists(atPath: path) else { throw ViyError(.badRequest, "\(path) is not there. Its disk may be disconnected.") }
        return found
    }

    // MARK: Folders that macOS keeps closed

    /// macOS guards external disks, Documents and the like. What starts in Terminal has the permission of Terminal; what ssh, launchd or a CI agent
    /// starts needs its own. Until somebody answers the question at the screen `open` does not return: on macOS 27.4 `viy start` hung behind a locked
    /// screen for eleven minutes without a word. After a refusal it fails, and the list of VMs would only be empty.
    ///
    /// Throws when this process may not read a folder of VMs. `asks` gets what to say of one that did not open in this time; then the answer is waited
    /// for, unless it throws.
    public func checkAccess(after seconds: Double = 5, asks: (ViyError) throws -> Void) throws {
        final class Opened: @unchecked Sendable { var error: Int32 = 0; let done = DispatchSemaphore(value: 0) }
        for f in [url] + folders {
            let o = Opened()
            Thread.detachNewThread {
                let d = Darwin.open(f.path, O_RDONLY | O_CLOEXEC)
                if d < 0 { o.error = errno } else { close(d) }
                o.done.signal()
            }
            if o.done.wait(timeout: .now() + seconds) == .timedOut { try asks(Self.closed(f.path, nil)); o.done.wait() }
            if o.error == EPERM || o.error == EACCES { throw Self.closed(f.path, o.error) }
        }
    }

    /// Who needs the permission depends on what started this process. No `error` means that there is no answer yet.
    static func closed(_ path: String, _ error: Int32?, _ environment: [String: String] = ProcessInfo.processInfo.environment) -> ViyError {
        let inSession = environment["VIY_SESSION"] == "here", far = inSession || environment["VIY_FAR"] ?? environment["SSH_CONNECTION"] != nil
        let who = inSession ? "ViyVM" : far ? "ssh" : "this program"
        func closed(_ message: String, _ hint: String) -> ViyError { ViyError(far ? .macUnavailable : .folderClosed, message, hint: hint) }
        // Or a disk that wakes up needs so long; nothing tells which it is.
        if error == nil { return closed("\(path) does not open. macOS probably asks at the screen\(far ? " of the Mac with the VMs" : "") whether \(who) may read it.", "Somebody has to allow it there.") }
        // The answer of macOS is always EPERM.
        if error == EACCES { return closed("\(path) can't be read: it belongs to somebody else, or its permissions do not allow it.", "See: ls -lde \(Checkup.quoted(path))") }
        let place = inSession ? "Privacy & Security > Files & Folders > ViyVM" : far ? "General > Sharing > Remote Login (i) > Allow full disk access for remote users"
            : "Privacy & Security > Files & Folders, for the application that started viy: Terminal, a CI agent"
        return closed("macOS does not let \(who) read \(path).", "Allow it\(far ? " on that Mac" : "") in System Settings > \(place).")
    }

    // MARK: Folders whose disk is not connected

    private var memory: URL { url.appending(path: "run/folders.json") }
    private func remembered() -> [String: [String]] { (try? JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: memory))) ?? [:] }

    /// Folders that are not there now, with the names of their VMs as they were last seen.
    public func away() -> [(folder: URL, names: [String])] {
        let gone = folders.filter { !FileManager.default.fileExists(atPath: $0.path) }
        if gone.isEmpty { return [] }
        let known = remembered()
        return gone.map { ($0, known[$0.path] ?? []) }
    }

    func remember() {
        guard !folders.isEmpty else { return }
        let before = remembered()
        let now = Dictionary(uniqueKeysWithValues: folders.map { f in (f.path, FileManager.default.fileExists(atPath: f.path) ? Self.names(in: f) : before[f.path] ?? []) })
        guard now != before else { return }
        try? FileManager.default.createDirectory(at: memory.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(now).write(to: memory, options: .atomic)
    }

    static func disconnected(_ name: String, _ folder: URL) -> ViyError { ViyError(.vmNotFound, "\"\(name)\" is in \(folder.path), which is not there now.", hint: "Connect the disk with this folder.") }

    /// VMs that can't be used: their disk is not connected, or a folder before theirs has a VM of the same name.
    func unusable() -> [VMSummary] {
        var used: Set<String> = [], out: [VMSummary] = []
        for p in places {
            for n in Self.names(in: p) where !used.insert(n.lowercased()).inserted {
                out.append(VMSummary(name: n, kind: "vm", state: VMSummary.nameTaken, folder: p.path, error: ViyError(.vmExists, "Another VM is called \"\(n)\" too, so \(p.appending(path: n).path) can't be used.", hint: "Rename this folder, or delete the other VM.")))
            }
        }
        return out + away().flatMap { f in f.names.map { VMSummary(name: $0, kind: "vm", state: VMSummary.away, folder: f.folder.path, error: Self.disconnected($0, f.folder)) } }
    }

    // MARK: The list of folders

    /// Adds a folder to the list. Its VMs, if it has some, appear at once.
    public static func add(folder: URL, support: URL = defaultURL, environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        let home = try changeable(support, environment), folder = folder.asWritten
        func no(_ why: String) -> ViyError { ViyError(.badRequest, "\(folder.path) can't be used: \(why)") }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &directory), directory.boolValue else { throw no("there is no such folder.") }
        guard FileManager.default.isWritableFile(atPath: folder.path) else { throw no("ViyVM may not write there.") }
        guard !folder.path.contains(":") else { throw no("its path has a colon.") }
        guard !folder.isInside(home.url), !home.url.isInside(folder) else { throw no("it and the main folder are one inside the other.") }
        guard !home.folders.contains(where: { folder.isInside($0) || $0.isInside(folder) }) else { throw no("it is in the list already, or inside a folder of the list.") }
        guard !isBundle(folder) else { throw no("it is a VM itself. Choose the folder where it lies.") }
        var disk = statfs()
        let format = statfs(folder.path, &disk) == 0 ? withUnsafeBytes(of: disk.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } : "?"
        guard format == "apfs" else { throw no("its disk has the format \(format), and VMs need APFS.") }
        // Before the VMs in it count: they may come from somebody else.
        try home.learnShares(support: support, now: true)
        try Preferences.update(support: support) { $0.folders = home.folders.map(\.path) + [folder.path] }
        Home(url: home.url, folders: home.folders + [folder]).remember()
    }

    /// Takes a folder off the list. The files stay.
    public static func remove(folder: URL, support: URL = defaultURL, environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        let home = try changeable(support, environment), path = folder.asWritten.path
        guard let folder = home.folders.first(where: { $0.isSame(folder) }) else { throw ViyError(.badRequest, "\(path) is not in the list.", hint: "See: viy config folders") }
        if let busy = names(in: folder).first(where: { VMLock.isHeld(folder.appending(path: $0)) }) { throw ViyError(.vmInUse, "\"\(busy)\" in this folder is running or being copied.", hint: "Stop it first: viy stop \(busy)") }
        let left = home.folders.filter { $0 != folder }.map(\.path)
        try Preferences.update(support: support) { $0.folders = left.isEmpty ? nil : left }
    }

    private static func changeable(_ support: URL, _ environment: [String: String]) throws -> Home {
        guard environment["VIY_HOME"]?.isEmpty != false else { throw ViyError(.badRequest, "VIY_HOME is set, so the list of folders is not used.", hint: "Set VIY_FOLDERS instead, with colons between the folders.") }
        return current(environment: environment, support: support)
    }

    // MARK: Moving

    /// Moves a stopped VM, with its saved state, to another of `places`. Within a disk that is instant. To another disk the files
    /// are copied and compared, and only then the old ones are deleted.
    public func move(_ name: String, to place: URL, progress: CopyProgress? = nil) throws {
        let vm = try open(.vms, name), place = try known(place), target = place.appending(path: name), files = FileManager.default
        guard !vm.url.deletingLastPathComponent().isSame(place) else { throw ViyError(.badRequest, "\"\(name)\" is in \(place.path) already.") }
        func put(_ from: URL) throws {
            guard renamex_np(from.path, target.path, UInt32(RENAME_EXCL)) != 0 else { return }
            if errno == EEXIST { throw ViyError(.vmExists, "\(target.path) already exists.") }
            throw ViyError(.internalError, "Can't create \(target.path): \(String(cString: strerror(errno))).")
        }
        if files.fileExists(atPath: target.path) { throw ViyError(.vmExists, "\(target.path) already exists.") }
        let lock = try VMLock(vm.url, .exclusive)
        defer { lock.release(); remember() }
        try files.createDirectory(at: place, withIntermediateDirectories: true)
        if Self.sameDisk(vm.url, place) { return try put(vm.url) }

        Self.sweep(place)
        let all = try files.contentsOfDirectory(at: vm.url, includingPropertiesForKeys: nil).filter { $0.lastPathComponent != "lock" }
        try Self.checkRoom(all, place)
        let partial = place.appending(path: ".partial-\(UUID().uuidString)")
        try files.createDirectory(at: partial, withIntermediateDirectories: false)
        let working = try VMLock(partial, .exclusive)
        defer { working.release() }
        do {
            let meter = CopyMeter(all, progress)
            for f in all {
                let new = partial.appending(path: f.lastPathComponent)
                // The only folder in a VM holds what was kept about frozen pictures: small files, and nobody has to compare them.
                if f.hasDirectoryPath { try files.copyItem(at: f, to: new) } else { try meter.copy(f, to: new) }
            }
            try put(partial)
        } catch { try? files.removeItem(at: partial); throw error }
        try Self.discard(vm.url)
    }
}

extension URL {
    /// The path without looking at the disk: `standardizedFileURL` turns /private/tmp into /tmp only while the folder is there, and a disconnected folder would no longer be found under its path.
    var asWritten: URL { URL(filePath: URL(fileURLWithPath: path).standardized.path, directoryHint: .isDirectory) }
    func isSame(_ other: URL) -> Bool { asWritten.path == other.asWritten.path || resolvingSymlinksInPath().path == other.resolvingSymlinksInPath().path }

    /// Also true for the folder itself.
    func isInside(_ folder: URL) -> Bool {
        let a = resolvingSymlinksInPath().pathComponents, b = folder.resolvingSymlinksInPath().pathComponents
        return a.starts(with: b)
    }
}

extension ViyError.Code {
    /// macOS does not let this program read the folder with the VMs.
    public static let folderClosed = Self(rawValue: "folder_closed")
}
