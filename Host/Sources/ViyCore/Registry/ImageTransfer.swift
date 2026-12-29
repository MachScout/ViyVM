import Foundation
import Synchronization
import ViyProtocol

/// What a push or a pull did.
public struct TransferredImage: Codable, Equatable, Sendable {
    public var name, reference, digest: String
    /// Pieces of the disk, and how many of them went over the network.
    public var pieces, moved: Int
    /// Size of the packed disk, and what of it went over the network.
    public var bytes, movedBytes: Int64
}

extension Home {
    /// 64 MB: a small change in the disk makes little new, and the list of the pieces of a 128 GB disk stays near 1 MB.
    public static let pieceMB = 64

    /// Several pieces at once, but not more than fit into some memory.
    private static func width(_ piece: Int) -> Int { min(6, max(2, (384 << 20) / max(1, piece))) }

    // MARK: Push

    /// Sends an image to a registry. The registry shows it only when all of it is there; what it has already is not sent again.
    /// The saved state stays here: it works only on this Mac.
    public func push(_ name: String, to ref: ImageReference, _ client: RegistryClient, pieceMB: Int = pieceMB, progress: CopyProgress? = nil) throws -> TransferredImage {
        guard ref.digest == nil else { throw ViyError(.badRequest, "An image is pushed under a tag; its digest comes from what is in it.") }
        guard (1...512).contains(pieceMB) else { throw ViyError(.badRequest, "A piece can have 1 to 512 MB, not \(pieceMB).") }
        var image = try open(.images, name)
        let lock = try VMLock(image.url, .shared)
        defer { lock.release() }
        image = try VMBundle(url: image.url)
        if let ready = image.meta.ready { throw ViyError(.badRequest, "Copies of \"\(name)\" go on from a saved desktop, and that works only on this Mac.", hint: "Push the image that it was made from, \(ready.image), and run on the other Mac: viy image ready <image>") }
        guard image.meta.growth == nil else { throw ViyError(.badRequest, "The disk of \"\(name)\" got bigger, and macOS in it has not taken the space yet.", hint: "Start a clone once, shut it down, and make a new image of it.") }

        let disk = try DiskFile(image.disk), size = disk.size, piece = pieceMB << 20, count = Int((size + Int64(piece) - 1) / Int64(piece)), repository = ref.repository
        guard size > 0 else { throw ViyError(.badVM, "The disk of \"\(name)\" is empty.") }
        // Checked before hours of sending: a piece takes about 450 bytes of the list.
        guard count * 460 < ImageManifest.limit else { throw ViyError(.badRequest, "The disk would have \(count) pieces, more than registries take.", hint: "Choose bigger pieces: --piece \(min(512, pieceMB * 4))") }
        let known = knownPieces(), meter = PieceMeter(count, progress)

        func send(_ d: Data, _ type: String) throws -> ImageManifest.Blob {
            let sum = Digested(d)
            if try !client.has(sum.digest, in: repository) { try client.upload(d, sum.digest, in: repository) }
            return .init(mediaType: type, size: sum.size, digest: sum.digest)
        }
        let settings = try send(ImageManifest.settings, ImageManifest.settingsType)
        let config = try send(VMBundle.encoder.encode(image.config.raw), ImageManifest.configType)
        // Most of a disk is empty. All those pieces are the same one.
        var empty: ImageManifest.Blob?
        if count > 1 {
            let zeros = Data(count: piece), packed = try LZ4.pack(zeros)
            let b = try send(packed, ImageManifest.diskType)
            empty = ImageManifest.piece(Digested(size: b.size, digest: b.digest), of: Digested(zeros))
        }
        let found = Mutex([ImageManifest.Blob?](repeating: nil, count: count))
        try parallel(count, width: Self.width(piece)) { [empty] i in
            let at = Int64(i) * Int64(piece), n = Int(min(Int64(piece), size - at))
            func have(_ b: ImageManifest.Blob, _ sent: Int64?) throws { found.withLock { $0[i] = b }; try meter.add(sent) }
            if let empty, n == piece, disk.isHole(at, n) { return try have(empty, nil) }
            let raw = try disk.read(at, n), sum = Digested(raw)
            if let empty, empty.annotations?[ImageManifest.pieceDigest] == sum.digest { return try have(empty, nil) }
            // Packed before, for the image that this one was made from: nothing to pack, and mostly nothing to send.
            if let old = known[sum.digest] {
                if try client.has(old.blob.digest, in: repository) { return try have(old.blob, nil) }
                if old.host == ref.host, old.repository != repository, try client.mount(old.blob.digest, from: old.repository, in: repository) { return try have(old.blob, nil) }
            }
            let packed = try LZ4.pack(raw), b = ImageManifest.piece(Digested(packed), of: sum)
            if try client.has(b.digest, in: repository) { return try have(b, nil) }
            try client.upload(packed, b.digest, in: repository)
            try have(b, b.size)
        }
        let pieces = found.withLock { $0.compactMap { $0 } }
        let nvram = try send(Data(contentsOf: image.nvram), ImageManifest.nvramType)
        let meta = JSONEncoder(); meta.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; meta.dateEncodingStrategy = .iso8601
        let manifest = ImageManifest(config: settings, layers: [config] + pieces + [nvram], annotations: [
            ImageManifest.diskSize: "\(size)", ImageManifest.uploaded: Date().formatted(.iso8601),
            ImageManifest.meta: String(decoding: try meta.encode(image.meta.travelling()), as: UTF8.self)])
        let data = try manifest.encoded()
        try client.put(data, ref)
        let digest = Digested(data).digest
        try image.mark(ref, digest, data)
        return TransferredImage(name: name, reference: "\(ref)", digest: digest, pieces: count, moved: meter.moved.pieces, bytes: pieces.reduce(0) { $0 + $1.size }, movedBytes: meter.moved.bytes)
    }

    /// Pieces of the images here that a registry knows, by the SHA-256 of what is in them.
    private func knownPieces() -> [String: (blob: ImageManifest.Blob, host: String, repository: String)] {
        var out: [String: (blob: ImageManifest.Blob, host: String, repository: String)] = [:]
        for n in names(.images) {
            guard let b = try? open(.images, n), let ref = b.meta.registry.flatMap({ try? ImageReference($0.reference) }), let pieces = try? b.manifest?.pieces() else { continue }
            for p in pieces { out[p.digest] = (p.blob, ref.host, ref.repository) }
        }
        return out
    }

    // MARK: Pull

    /// Gets an image from a registry. It appears whole or not at all; a pull that was interrupted goes on.
    /// When a similar image is here already, only the difference is fetched, and the rest shares its place on the disk.
    public func pull(_ ref: ImageReference, as name: String? = nil, _ client: RegistryClient, replace: Bool = false, progress: CopyProgress? = nil) throws -> TransferredImage {
        let name = name ?? ref.localName, target = try bundleURL(.images, name), files = FileManager.default
        let data = try client.manifest(ref), manifest = try ImageManifest(data), digest = Digested(data).digest, pieces = try manifest.pieces()
        var out = TransferredImage(name: name, reference: "\(ref)", digest: digest, pieces: pieces.count, moved: 0, bytes: pieces.reduce(0) { $0 + $1.blob.size }, movedBytes: 0)
        func old() -> VMBundle? { try? open(.images, name) }
        if old()?.meta.registry?.digest == digest { return out }
        func taken() -> ViyError { ViyError(.vmExists, "There is another image \"\(name)\" here.", hint: "Give this one a name with --name, or put it in place of the old one with --replace. VMs made from the old one stay.") }
        if files.fileExists(atPath: target.path), !replace { throw taken() }

        let folder = folder(.images)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        Self.sweepPulls(folder)
        let partial = folder.appending(path: Self.pulling + digest.dropFirst(7).prefix(32))
        try files.createDirectory(at: partial, withIntermediateDirectories: true)
        let lock: VMLock
        do { lock = try VMLock(partial, .exclusive) } catch { throw ViyError(.vmInUse, "This image is being pulled already.") }
        defer { lock.release() }

        // Not left over, and the network is asked for it first: a wrong one ends here and not after the disk.
        let config = try client.blob(manifest.layers[0], in: ref.repository)
        guard let raw = try? JSONDecoder().decode([String: JSONValue].self, from: config) else { throw ImageManifest.bad("its config.json is not valid JSON") }
        if let problem = VMConfig(raw: raw).problem { throw ImageManifest.bad(problem) }
        if let format = raw["diskFormat"]?.string, format != "raw" { throw ImageManifest.bad("its disk has the format \(format), and ViyVM needs raw") }

        let file = partial.appending(path: "disk.img")
        if !files.fileExists(atPath: file.path) {
            let base = nearest(pieces)
            if let base, let hold = try? VMLock(base.url, .shared) {
                defer { hold.release() }
                // Without instant copies everything is fetched.
                _ = clonefile(base.disk.path, file.path, 0)
            }
            let have = files.fileExists(atPath: file.path) ? Set((try? base?.manifest?.pieces())?.map { "\($0.at) \($0.digest)" } ?? []) : []
            let need = pieces.filter { !have.contains("\($0.at) \($0.digest)") }.reduce(0) { $0 + Int($1.blob.size) }
            do { try Self.checkFree(need, folder) } catch { try? files.removeItem(at: file); throw error }
        }
        let disk = try DiskFile(file, write: true), meter = PieceMeter(pieces.count, progress)
        try disk.resize(pieces.last.map { $0.at + Int64($0.size) } ?? 0)
        let usual = pieces[0].size, zeros = Digested(Data(count: usual)).digest
        try parallel(pieces.count, width: Self.width(pieces.map(\.size).max() ?? 1)) { i in
            let p = pieces[i]
            // What is there comes from a similar image or from an earlier try. It is believed only when it is the same.
            if disk.isHole(p.at, p.size) {
                if p.size == usual, p.digest == zeros { return try meter.add(nil) }
            } else if try disk.digest(p.at, p.size) == p.digest { return try meter.add(nil) }
            if p.size == usual, p.digest == zeros { try disk.write(Data(count: usual), p.at); return try meter.add(nil) }
            let raw = try LZ4.unpack(client.blob(p.blob, in: ref.repository), size: p.size)
            guard Digested(raw).digest == p.digest else { throw ImageManifest.bad("a part of its disk is not what its description says") }
            try disk.write(raw, p.at)
            try meter.add(p.blob.size)
        }
        try disk.settle()

        try client.blob(manifest.layers.last!, in: ref.repository).write(to: partial.appending(path: "nvram.bin"))
        let told = manifest.annotations?[ImageManifest.meta].flatMap { try? VMBundle.decoder.decode(VMMeta.self, from: Data($0.utf8)) }
        var meta = (told ?? VMMeta(origin: "\(ref)")).travelling()
        meta.createdAt = Date()
        var image = VMBundle(url: partial, config: VMConfig(raw: raw), meta: meta)
        try image.mark(ref, digest, data)

        // Rules for agents belong to the name on this Mac: a newer image must not take them away. The file stays as it is, also one that can't be read.
        let rules = partial.appending(path: Self.policyName)
        try? files.removeItem(at: rules)
        if replace, let old = old() {
            let hold = try VMLock(old.url, .exclusive), theirs = old.url.appending(path: Self.policyName)
            defer { hold.release() }
            if files.fileExists(atPath: theirs.path) { try files.copyItem(at: theirs, to: rules) }
            try Self.discard(old.url)
        }
        guard renamex_np(partial.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw taken() }
            throw ViyError(.internalError, "Can't create \(target.path): \(String(cString: strerror(errno))).")
        }
        (out.moved, out.movedBytes) = meter.moved
        return out
    }

    private static let pulling = ".pull-"

    /// The image here that has most of these pieces at the same places, not counting empty ones.
    private func nearest(_ pieces: [ImageManifest.Piece]) -> VMBundle? {
        let zeros = pieces.first.map { Digested(Data(count: $0.size)).digest }
        let wanted = Set(pieces.filter { $0.digest != zeros }.map { "\($0.at) \($0.digest)" })
        return names(.images).compactMap { try? open(.images, $0) }.map { b in (b, ((try? b.manifest?.pieces()) ?? []).count { wanted.contains("\($0.at) \($0.digest)") }) }
            .filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0
    }

    /// Pulls that were interrupted. The same pull goes on with what is there.
    static func brokenPulls(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(pulling) }.map { folder.appending(path: $0) }.filter { !VMLock.isHeld($0) }
    }

    /// Those that nobody went on with for a week.
    private static func sweepPulls(_ folder: URL) {
        let files = FileManager.default
        for left in brokenPulls(folder) {
            let disk = left.appending(path: "disk.img")
            guard let at = (try? files.attributesOfItem(atPath: files.fileExists(atPath: disk.path) ? disk.path : left.path))?[.modificationDate] as? Date, Date().timeIntervalSince(at) > 7 * 86400 else { continue }
            try? files.removeItem(at: left)
        }
    }
}

extension VMBundle {
    /// The description of the image in the registry, kept to know its pieces. An image does not change, so it goes on being right.
    var manifest: ImageManifest? { (try? Data(contentsOf: url.appending(path: ImageManifest.file))).flatMap { try? ImageManifest($0) } }

    mutating func mark(_ ref: ImageReference, _ digest: String, _ manifest: Data) throws {
        meta.registry = RegistryMark(reference: "\(ref)", digest: digest)
        try manifest.write(to: url.appending(path: ImageManifest.file), options: .atomic)
        try save()
    }
}

extension VMMeta {
    /// Without what may come only from a person at this Mac: an image or a VM of somebody else must not open folders here or name any
    /// account of the person as the user of its VMs.
    public func fromElsewhere() -> VMMeta {
        var m = self
        m.extras?.shares = nil
        if m.extras == VMExtras() { m.extras = nil }
        // It is shown as part of a command that a person copies, so it has to be a name such as ViyVM gives itself.
        if let a = m.macAccount, !a.hasPrefix("macos:") || (try? Home.check(name: String(a.dropFirst(6)))) == nil { m.macAccount = nil }
        func plain(_ s: String?) -> String? { s.map { String(String.UnicodeScalarView($0.unicodeScalars.filter { $0.properties.generalCategory != .control && $0.properties.generalCategory != .format }.prefix(200))) } }
        m.origin = plain(m.origin); m.os = plain(m.os); m.toolsVersion = plain(m.toolsVersion)
        return m
    }

    /// Without what belongs to one Mac or one run. On the way back too.
    func travelling() -> VMMeta {
        var m = fromElsewhere()
        m.network = nil; m.testOwner = nil; m.prepared = nil; m.ready = nil; m.growth = nil; m.registry = nil
        return m
    }
}
