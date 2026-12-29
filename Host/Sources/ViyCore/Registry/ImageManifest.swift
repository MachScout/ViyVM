import CryptoKit
import Foundation
import ViyProtocol

/// What a registry keeps about an image: a list of files. The layout is the one that Tart reads, `config.json`, the disk in pieces,
/// `nvram.bin`, and nothing else among them, so what only ViyVM knows is in an annotation.
struct ImageManifest: Codable, Equatable, Sendable {
    struct Blob: Codable, Equatable, Sendable {
        var mediaType: String
        var size: Int64
        var digest: String
        var annotations: [String: String]?
    }
    var schemaVersion = 2
    var mediaType: String? = Self.type
    var config: Blob
    var layers: [Blob]
    var annotations: [String: String]?

    static let type = "application/vnd.oci.image.manifest.v1+json", settingsType = "application/vnd.oci.image.config.v1+json"
    static let configType = "application/vnd.cirruslabs.tart.config.v1", diskType = "application/vnd.cirruslabs.tart.disk.v2", nvramType = "application/vnd.cirruslabs.tart.nvram.v1"
    static let pieceSize = "org.cirruslabs.tart.uncompressed-size", pieceDigest = "org.cirruslabs.tart.uncompressed-content-digest"
    static let diskSize = "org.cirruslabs.tart.uncompressed-disk-size", uploaded = "org.cirruslabs.tart.upload-time"
    static let meta = "com.machscout.viyvm.meta"
    /// Registries have to take 4 MB; some take no more.
    static let limit = 4 << 20
    static let file = "manifest.json"

    /// Of the OCI format, where nothing about a VM fits. Tart reads the format of the disk here.
    static let settings = Data(#"{"architecture":"arm64","config":{"Labels":{"org.cirruslabs.tart.disk.format":"raw"}},"os":"darwin","rootfs":{"diff_ids":[],"type":"layers"}}"#.utf8)

    /// A part of the disk.
    struct Piece: Equatable, Sendable {
        var blob: Blob
        /// Place in the disk, and size and SHA-256 of what is there.
        var at: Int64
        var size: Int
        var digest: String
    }

    static func piece(_ blob: Digested, of raw: Digested) -> Blob {
        Blob(mediaType: diskType, size: blob.size, digest: blob.digest, annotations: [pieceSize: "\(raw.size)", pieceDigest: raw.digest])
    }

    init(config: Blob, layers: [Blob], annotations: [String: String]?) { self.config = config; self.layers = layers; self.annotations = annotations }

    /// Comes from the network: everything that the rest relies on is checked here.
    init(_ data: Data) throws {
        struct Kind: Decodable { var mediaType: String?; var manifests: [JSONValue]? }
        if let k = try? JSONDecoder().decode(Kind.self, from: data), k.manifests != nil { throw Self.bad("it is a list of images for several systems") }
        do { self = try JSONDecoder().decode(Self.self, from: data) } catch { throw Self.bad("its description can't be read") }
        guard schemaVersion == 2, layers.allSatisfy({ ImageReference.isDigest($0.digest) && $0.size >= 0 && $0.size <= 2 << 30 }) else { throw Self.bad("its description is damaged") }
        guard layers.count >= 3, layers.first?.mediaType == Self.configType, layers.last?.mediaType == Self.nvramType else { throw Self.bad("it is not an image of ViyVM or Tart") }
        guard layers[0].size <= 1 << 20, layers.last!.size <= 256 << 20 else { throw Self.bad("its description is damaged") }
        guard layers.dropFirst().dropLast().allSatisfy({ $0.mediaType == Self.diskType }) else { throw Self.bad("its disk has a format that only Tart knows") }
        _ = try pieces()
    }

    static func bad(_ why: String) -> ViyError { ViyError(.badVM, "This image can't be used: \(why).") }

    func pieces() throws -> [Piece] {
        var at: Int64 = 0
        let all = try layers.dropFirst().dropLast().map { b -> Piece in
            guard let size = b.annotations?[Self.pieceSize].flatMap({ Int($0) }), (1...(1 << 30)).contains(size), let digest = b.annotations?[Self.pieceDigest], ImageReference.isDigest(digest) else { throw Self.bad("the description of its disk is damaged") }
            defer { at += Int64(size) }
            return Piece(blob: b, at: at, size: size, digest: digest)
        }
        if let whole = annotations?[Self.diskSize], Int64(whole) != at { throw Self.bad("a part of its disk is missing") }
        return all
    }

    func encoded() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }
}

/// Size and SHA-256 of some bytes.
struct Digested: Equatable, Sendable {
    var size: Int64
    var digest: String
    init(size: Int64, digest: String) { self.size = size; self.digest = digest }
    init(_ d: Data) { size = Int64(d.count); digest = Self.text(SHA256.hash(data: d)) }
    static func text(_ d: SHA256.Digest) -> String { "sha256:" + d.map { String(format: "%02x", $0) }.joined() }
}
