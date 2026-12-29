import Foundation
import ViyProtocol

/// `config.json`: the same keys as Tart's. Keys we don't know are kept.
public struct VMConfig: Sendable, Equatable {
    public private(set) var raw: [String: JSONValue]

    public init(raw: [String: JSONValue]) { self.raw = raw }

    public init(hardwareModel: Data, machineIdentifier: Data, macAddress: String, cpuCount: Int, cpuCountMin: Int,
                memorySize: UInt64, memorySizeMin: UInt64, width: Int = 1280, height: Int = 800) {
        raw = ["version": .int(1), "os": .string("darwin"), "arch": .string("arm64"), "diskFormat": .string("raw"),
               "cpuCountMin": .int(Int64(cpuCountMin)), "memorySizeMin": .int(Int64(memorySizeMin))]
        self.hardwareModel = hardwareModel; self.machineIdentifier = machineIdentifier; self.macAddress = macAddress
        self.cpuCount = cpuCount; self.memorySize = memorySize; display = (width, height)
    }

    public var hardwareModel: Data {
        get { data("hardwareModel") } set { raw["hardwareModel"] = .string(newValue.base64EncodedString()) }
    }
    /// `VZMacMachineIdentifier` data; Tart calls the key `ecid`.
    public var machineIdentifier: Data {
        get { data("ecid") } set { raw["ecid"] = .string(newValue.base64EncodedString()) }
    }
    public var macAddress: String { get { raw["macAddress"]?.string ?? "" } set { raw["macAddress"] = .string(newValue) } }
    public var cpuCount: Int { get { raw["cpuCount"]?.int ?? 0 } set { raw["cpuCount"] = .int(Int64(newValue)) } }
    public var memorySize: UInt64 {
        get { UInt64(clamping: raw["memorySize"]?.int ?? 0) } set { raw["memorySize"] = .int(Int64(newValue)) }
    }
    public var display: (width: Int, height: Int) {
        get { (raw["display"]?["width"]?.int ?? 0, raw["display"]?["height"]?.int ?? 0) }
        set {
            var d: [String: JSONValue] = [:]
            if case .object(let old) = raw["display"] { d = old }
            d["width"] = .int(Int64(newValue.width)); d["height"] = .int(Int64(newValue.height))
            raw["display"] = .object(d)
        }
    }

    private func data(_ key: String) -> Data { raw[key]?.string.flatMap { Data(base64Encoded: $0) } ?? Data() }

    /// What is wrong with the file, or nil.
    var problem: String? {
        if raw["os"]?.string.map({ $0 != "darwin" }) ?? false { return "it is not a macOS VM" }
        if hardwareModel.isEmpty { return "hardwareModel is missing or not base64" }
        if machineIdentifier.isEmpty { return "ecid is missing or not base64" }
        if macAddress.isEmpty { return "macAddress is missing" }
        if cpuCount < 1 || memorySize < 1 { return "cpuCount or memorySize is missing" }
        if !(320...8192).contains(display.width) || !(240...8192).contains(display.height) { return "display size is missing or out of range" }
        return nil
    }
}

/// `viy.json`: what only ViyVM knows about an image or a VM.
public struct VMMeta: Codable, Sendable, Equatable {
    /// Where it came from: an image name or an IPSW.
    public var origin: String?
    public var createdAt: Date?
    public var toolsVersion: String?
    /// Version of macOS in it, known since its guest tools first answered.
    public var os: String?
    public var accessibility: Bool?
    /// Name of the credentials account with the local user.
    public var macAccount: String?
    /// Set while the VM is saved, if it ran with network control: its rules. Without that it would find another network when it goes on.
    public var network: NetworkRules?
    /// The guest scrolls in the natural direction, as macOS does until told otherwise.
    public var naturalScrolling: Bool?
    /// The process of tests that made this VM. When it is gone nobody needs the VM: it switches off, and the next tests delete it.
    public var testOwner: ProcessMark?
    /// Set for an image that tests prepared: from what, so that they know when it is out of date.
    public var prepared: PreparedMark?
    /// Set for an image whose copies go on from a saved desktop.
    public var ready: ReadyMark?
    /// Settings that `config.json` has no place for.
    public var extras: VMExtras?
    /// Set while the disk is bigger than macOS in the VM knows.
    public var growth: DiskGrowth?
    /// What the guest tools said they can do as root.
    public var toolsCan: [String]?
    /// Its guest tools have proven that they are the real ones, so nobody is believed there without that any more. Copies keep it.
    public var provenTools: Bool?
    /// Guest tools have answered in it, or in what it was copied from. Otherwise nobody knows whether there are any.
    public var hasTools: Bool { toolsVersion != nil || toolsCan != nil }
    /// macOS is installed, and a person still has to go through its first start.
    public var needsSetup: Bool?
    /// The same image in a registry, when it was pushed or pulled.
    public var registry: RegistryMark?
    public init(origin: String? = nil, createdAt: Date? = nil) { self.origin = origin; self.createdAt = createdAt }
}

public struct PreparedMark: Codable, Equatable, Sendable {
    public var image, name, key: String
    public init(image: String, name: String, key: String) { self.image = image; self.name = name; self.key = key }
}

/// A folder with one image or VM.
public struct VMBundle: Sendable {
    public let url: URL
    public var config: VMConfig
    public var meta: VMMeta

    public var name: String { url.lastPathComponent }
    /// Set for a VM of another program, whose files have other names.
    public var source: (disk: URL, nvram: URL)?
    public var disk: URL { source?.disk ?? url.appending(path: "disk.img") }
    public var nvram: URL { source?.nvram ?? url.appending(path: "nvram.bin") }
    public var log: URL { url.appending(path: "run.log") }
    /// Memory and devices of a VM that was saved instead of shut down. It fits only the disk as it was at that moment,
    /// so it goes away before the VM runs again.
    public var savedState: URL { url.appending(path: "state.vzvmsave") }
    public var savedAt: Date? { (try? FileManager.default.attributesOfItem(atPath: savedState.path))?[.modificationDate] as? Date }
    var configURL: URL { url.appending(path: "config.json") }
    var metaURL: URL { url.appending(path: "viy.json") }

    public init(url: URL, config: VMConfig, meta: VMMeta) { self.url = url; self.config = config; self.meta = meta }

    public init(url: URL) throws {
        func bad(_ file: String, _ why: String) -> ViyError {
            ViyError(.badVM, "\(url.lastPathComponent)/\(file) can't be used: \(why).")
        }
        let raw: [String: JSONValue]
        do { raw = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: url.appending(path: "config.json"))) }
        catch { throw bad("config.json", "it is not valid JSON") }
        let config = VMConfig(raw: raw)
        if let problem = config.problem { throw bad("config.json", problem) }
        var meta = VMMeta()
        if let data = try? Data(contentsOf: url.appending(path: "viy.json")) {
            do { meta = try Self.decoder.decode(VMMeta.self, from: data) } catch { throw bad("viy.json", "it is not valid JSON") }
        }
        self.init(url: url, config: config, meta: meta)
    }

    public func save() throws {
        try Self.encoder.encode(config.raw).write(to: configURL, options: .atomic)
        try Self.encoder.encode(meta).write(to: metaURL, options: .atomic)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; e.dateEncodingStrategy = .iso8601; return e
    }()
    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

/// Which file or folder it is, whatever its path is called.
public struct FileID: Equatable, Sendable { var disk: dev_t, node: ino_t }
extension URL {
    /// Nil when nothing is there.
    public var fileID: FileID? {
        var s = stat()
        return stat(path, &s) == 0 ? FileID(disk: s.st_dev, node: s.st_ino) : nil
    }
}
