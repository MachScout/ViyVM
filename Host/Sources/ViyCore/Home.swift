import Foundation
import ViyProtocol

/// The folder with images, VMs, IPSW files and sockets.
public struct Home: Sendable, Equatable {
    public let url: URL
    /// More folders with VMs, maybe on other disks. The VMs lie directly in them; images, sockets and builds are only in the main one.
    public let folders: [URL]

    public init(url: URL, folders: [URL] = []) {
        let url = url.standardizedFileURL
        self.url = url
        var seen: Set<String> = []
        self.folders = folders.map(\.asWritten).filter { !$0.isInside(url) && seen.insert($0.path).inserted }
    }

    /// `VIY_HOME`, then the folder saved by `viy config home`, then Application Support. With `VIY_HOME` the other folders come only from `VIY_FOLDERS`, divided by colons.
    public static func current(environment: [String: String] = ProcessInfo.processInfo.environment,
                               support: URL = defaultURL) -> Home {
        if let path = environment["VIY_HOME"], !path.isEmpty { return Home(url: URL(fileURLWithPath: path), folders: (environment["VIY_FOLDERS"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }) }
        let p = Preferences.read(support: support)
        return Home(url: p.home.map { URL(fileURLWithPath: $0) } ?? support, folders: (p.folders ?? []).map { URL(fileURLWithPath: $0) })
    }

    public static let defaultURL: URL = {
        #if DEBUG
        // Checks must not touch what the person has set.
        if let path = ProcessInfo.processInfo.environment["VIY_SUPPORT"], !path.isEmpty { return URL(fileURLWithPath: path) }
        #endif
        return URL.applicationSupportDirectory.appending(path: "ViyVM")
    }()

    public static var isFromEnvironment: Bool { ProcessInfo.processInfo.environment["VIY_HOME"]?.isEmpty == false }

    /// Remembers the folder for later runs.
    public static func save(_ home: URL, support: URL = defaultURL) throws {
        // Before VMs from elsewhere can come with the new folder.
        try current(support: support).learnShares(support: support, now: true)
        try Preferences.update(support: support) { $0.home = home.standardizedFileURL.path }
    }

    public enum Kind: String, Sendable, Codable, CaseIterable { case images, vms }

    public func folder(_ kind: Kind) -> URL { url.appending(path: kind.rawValue) }

    public func bundleURL(_ kind: Kind, _ name: String) throws -> URL {
        try Self.check(name: name)
        let usual = folder(kind).appending(path: name)
        guard kind == .vms, !folders.isEmpty else { return usual }
        return places.map { $0.appending(path: name) }.first(where: Self.isBundle) ?? usual
    }
    /// Things in the making, each in a folder with its `build.json`.
    public var buildsFolder: URL { url.appending(path: "builds") }
    static func isBundle(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.appending(path: "config.json").path) }

    /// Names become folder and socket names, so they stay simple.
    public static func check(name: String) throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard (1...64).contains(name.count), !name.hasPrefix("."), !name.hasPrefix("-"),
              name.unicodeScalars.allSatisfy(allowed.contains) else {
            throw ViyError(.badRequest, "Bad name \"\(name)\".", hint: "Use up to 64 letters, digits, dots, dashes and underscores.")
        }
    }

    public func open(_ kind: Kind, _ name: String) throws -> VMBundle {
        let url = try bundleURL(kind, name)
        guard Self.isBundle(url) else {
            if kind == .vms, let gone = away().first(where: { $0.names.contains(name) }) { throw Self.disconnected(name, gone.folder) }
            if let e = unfinished(name) { throw e }
            throw ViyError(.vmNotFound, "No \(kind == .vms ? "VM" : "image") named \"\(name)\".", hint: "Run: viy list")
        }
        return try VMBundle(url: url)
    }

    /// A VM, or the image if there is no VM with this name.
    public func find(_ name: String) throws -> VMBundle {
        do { return try open(.vms, name) } catch let e as ViyError where e.code == .vmNotFound { return try open(.images, name) }
    }

    public func names(_ kind: Kind) -> [String] {
        Set((kind == .vms ? places : [folder(kind)]).flatMap(Self.names)).sorted()
    }
    static func names(in folder: URL) -> [String] {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return all.filter { !$0.hasPrefix(".") && isBundle(folder.appending(path: $0)) }.sorted()
    }

    // MARK: Sockets

    /// Longest socket path `sockaddr_un` takes, without the ending zero.
    static let maxSocketPath = 103

    /// Where the runner of this VM listens. Long home paths fall back to the temporary folder.
    public func socketURL(_ name: String, temporary: URL = FileManager.default.temporaryDirectory) throws -> URL {
        try Self.check(name: name)
        let direct = url.appending(path: "run/\(name).sock")
        if direct.path.utf8.count <= Self.maxSocketPath { return direct }
        // The home is part of the name: two homes can have VMs with one name.
        let tag = String(url.path.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }, radix: 36)
        let short = temporary.appending(path: "viy/\(tag)-\(name).sock")
        if short.path.utf8.count <= Self.maxSocketPath { return short }
        let hashed = String(name.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }, radix: 36)
        return temporary.appending(path: "viy/\(tag)-\(hashed).sock")
    }
}
