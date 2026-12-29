import Foundation
import ViyProtocol

public enum IdentityChoice: Equatable, Sendable {
    /// Old model keeps the ECID, so the UDID stays in the profile; a new model gets a new one, so clones can run together.
    case automatic
    case keep, new
    case ecid(UInt64)

    func identifier(for source: VMConfig) -> Data {
        switch self {
        case .keep: source.machineIdentifier
        case .new: MachineIdentity.identifier(ecid: MachineIdentity.randomECID())
        case .ecid(let e): MachineIdentity.identifier(ecid: e)
        case .automatic:
            MachineIdentity.modelVersion(source.hardwareModel) == 1
                ? source.machineIdentifier : MachineIdentity.identifier(ecid: MachineIdentity.randomECID())
        }
    }
}

extension Home {
    /// Copies a stopped image or VM to `vms/<name>` (or `images/<name>`). The copy appears whole or not at all.
    /// A saved state goes along unless `state` is false. It only fits the same ECID and network address, so the copy keeps both.
    /// `place` is one of `places`. A copy to another disk is always a full one.
    /// `source` is a VM or an image. Whoever means one of them says so with `from`: a folder of VMs from elsewhere may have one with the name of an image.
    @discardableResult
    public func clone(_ source: String, from: Kind? = nil, to name: String, kind: Kind = .vms, identity: IdentityChoice = .automatic,
                      fullCopy: Bool = false, state: Bool = true, testOwner: ProcessMark? = nil, ready: ReadyMark? = nil, in place: URL? = nil, progress: CopyProgress? = nil) throws -> VMBundle {
        let isImage = from == .images || from == nil && names(.images).contains(source)
        if from == nil, isImage, names(.vms).contains(source) { throw ViyError(.badRequest, "Both an image and a VM are called \"\(source)\".", hint: "Rename the folder of one of them.") }
        // An image has no shared folders. One that names some was made elsewhere.
        return try Self.copy(open(isImage ? .images : .vms, source), to: target(kind, name, in: place), identity: identity, fullCopy: fullCopy, state: state, testOwner: testOwner, ready: ready, shares: kind == .vms && !isImage, rules: kind == .vms ? policy(nil) : nil, progress: progress)
    }

    /// The same for folders that are neither images nor VMs, such as the steps of a build. `rules` are those for new VMs.
    /// `foreign` is for the VM of somebody else: nothing is written into its folder.
    @discardableResult
    public static func copy(_ from: VMBundle, to target: URL, identity: IdentityChoice = .keep, fullCopy: Bool = false, state: Bool = true, testOwner: ProcessMark? = nil, ready: ReadyMark? = nil, shares: Bool = true, rules: Policy? = nil, foreign: Bool = false, progress: CopyProgress? = nil) throws -> VMBundle {
        let source = from.name, name = target.lastPathComponent, folder = target.deletingLastPathComponent()
        let files = FileManager.default
        func taken() -> ViyError { ViyError(.vmExists, "\"\(name)\" already exists.", hint: "Choose another name or delete it.") }
        if files.fileExists(atPath: target.path) { throw taken() }
        let lock = foreign ? nil : try VMLock(from.url, .shared), theirs = foreign ? try SourceLock(from) : nil
        defer { lock?.release(); theirs?.release() }
        // Shared folders belong to one Mac, so images don't keep them; and a saved state fits only with them.
        let withoutShares = !shares && from.meta.extras?.shares != nil
        let withState = state && !withoutShares && files.fileExists(atPath: from.savedState.path)
        if withState, identity != .automatic, identity != .keep {
            throw ViyError(.badRequest, "\"\(source)\" has a saved state, which only fits its own ECID.", hint: "Keep the ECID, or copy without the state: --no-state.")
        }

        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appending(path: ".partial-\(UUID().uuidString)")
        sweep(folder)
        let moved = [(from.disk, "disk.img"), (from.nvram, "nvram.bin")] + (withState ? [(from.savedState, from.savedState.lastPathComponent)] : [])
        let full = fullCopy || !sameDisk(from.url, folder)
        if full { try checkRoom(moved.map(\.0), folder) }
        try files.createDirectory(at: partial, withIntermediateDirectories: false)
        let working = try VMLock(partial, .shared)
        defer { working.release() }
        do {
            let meter = CopyMeter(moved.map(\.0), progress)
            var copy = VMBundle(url: partial, config: from.config, meta: from.meta)
            for (file, new) in moved {
                let to = partial.appending(path: new)
                if full { try meter.copy(file, to: to) } else { try cloneFile(file, to: to) }
                // The copy of a file that nobody may change could not be used.
                if foreign { chflags(to.path, 0); chmod(to.path, 0o600) }
            }
            try theirs?.check(from)
            if !withState {
                copy.config.macAddress = MachineIdentity.randomMAC()
                copy.config.machineIdentifier = identity.identifier(for: from.config)
            }
            // Rules stay with the VM they were made for.
            copy.meta.network = withState && from.meta.network != nil ? NetworkRules() : nil
            if withoutShares { copy.meta.extras?.shares = nil; if copy.meta.extras == VMExtras() { copy.meta.extras = nil } }
            copy.meta.origin = ready?.image ?? from.name
            copy.meta.testOwner = testOwner
            copy.meta.prepared = nil
            copy.meta.ready = ready
            copy.meta.registry = nil
            copy.meta.createdAt = Date()
            try copy.save()
            try save(inherited(from: from.url, newVMs: rules), in: partial)
            // Fails if the name was taken meanwhile; never replaces.
            guard renamex_np(partial.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw taken() }
                throw ViyError(.internalError, "Can't create \(target.path): \(String(cString: strerror(errno))).")
            }
        } catch {
            try? files.removeItem(at: partial)
            throw error
        }
        return try VMBundle(url: target)
    }

    private static func cloneFile(_ from: URL, to: URL) throws {
        guard clonefile(from.path, to.path, 0) != 0 else { return }
        if errno == ENOTSUP || errno == EXDEV {
            throw ViyError(.cloneUnsupported, "This volume can't clone files instantly.", hint: "Use an APFS volume, or add --full-copy.")
        }
        throw ViyError(.internalError, "Cloning \(from.lastPathComponent) failed: \(String(cString: strerror(errno))).")
    }

    /// Makes an image of a stopped VM. It keeps the identity: an image is started only through its clones.
    @discardableResult
    public func makeImage(_ vm: String, name: String, state: Bool = true, ready: ReadyMark? = nil) throws -> VMBundle {
        _ = try open(.vms, vm)
        return try clone(vm, from: .vms, to: name, kind: .images, identity: .keep, state: state, ready: ready)
    }

    /// Deletes a stopped VM.
    public func deleteVM(_ name: String) throws { try delete(.vms, name) }

    /// Deletes a VM or an image for good. Fails while it runs or is being cloned.
    public func delete(_ kind: Kind, _ name: String) throws {
        let vm = try open(kind, name)
        let lock = try VMLock(vm.url, .exclusive)
        // A runner that was killed leaves its socket behind, and nobody would ever ask for it again.
        if kind == .vms, let socket = try? socketURL(name) { try? FileManager.default.removeItem(at: socket) }
        FrozenPictures.outlive(vm, in: self)
        // Out of sight first: an interrupted delete leaves no half VM under its name.
        try Self.discard(vm.url)
        lock.release()
    }

    static func discard(_ bundle: URL) throws {
        let gone = bundle.deletingLastPathComponent().appending(path: ".deleted-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: bundle, to: gone)
        try FileManager.default.removeItem(at: gone)
    }
}
