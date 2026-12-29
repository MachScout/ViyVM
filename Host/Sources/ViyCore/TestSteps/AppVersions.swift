import CryptoKit
import Foundation
import Security
import ViyProtocol

/// One version of an application, read from its files on this Mac. Nothing of it is run here.
public struct AppVersion: Codable, Hashable, Sendable, CustomStringConvertible {
    /// As it was found: an `.app`, or a `.zip`, `.dmg` or `.pkg` with one in it.
    public let file: URL
    /// The application itself; a copy out of the archive, if it was in one.
    public let app: URL
    /// The package that installs it, if it comes in one.
    public let installer: URL?
    /// Where it is in the VM after `install`.
    public let path: String
    /// `CFBundleIdentifier`, `CFBundleShortVersionString` and `CFBundleVersion`.
    public let id, version, build: String
    public let signature: AppSignature

    public var name: String { URL(filePath: path).deletingPathExtension().lastPathComponent }
    public var description: String { "\(name) \(version)" + (build.isEmpty || build == version ? "" : " (\(build))") }

    /// `ids` choose the application when there are several in the file.
    package init(_ file: URL, _ ids: [String], _ archives: Archives) throws {
        let all = try Self.read(file, ids, archives)
        guard let one = all.first else { throw ViyError(.testStep, "There is no application\(ids.isEmpty ? "" : " " + ids.joined(separator: " or ")) in \(file.path).") }
        try Self.checkOne(all, ids, file)
        self = one
    }

    private init(file: URL, found: Archives.Found, info: [String: Any]) throws {
        self.file = file; app = found.app; installer = found.installer; path = found.path
        guard let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { throw ViyError(.testStep, "\(found.app.path) has no CFBundleIdentifier in its Info.plist.") }
        let short = info["CFBundleShortVersionString"] as? String ?? "", build = info["CFBundleVersion"] as? String ?? ""
        guard !short.isEmpty || !build.isEmpty else { throw ViyError(.testStep, "\(found.app.path) does not say its version in its Info.plist.") }
        self.id = id; self.build = build; version = short.isEmpty ? build : short
        signature = AppSignature(found.app)
    }

    /// Info.plist as it is on the disk now: `Bundle` would remember an earlier one of the same path.
    package static func info(_ bundle: URL) -> [String: Any]? {
        for place in ["Contents/Info.plist", "Info.plist"] {
            if let d = try? Data(contentsOf: bundle.appending(path: place)) { return (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] }
        }
        return nil
    }

    static func read(_ file: URL, _ ids: [String], _ archives: Archives) throws -> [AppVersion] {
        guard FileManager.default.fileExists(atPath: file.path) else { throw ViyError(.testStep, "\(file.path) is not there.") }
        let found = try archives.applications(in: file).compactMap { f in Self.info(f.app).map { (f, $0) } }
        let wanted = ids.isEmpty ? found : found.filter { ids.contains($0.1["CFBundleIdentifier"] as? String ?? "") }
        // What lies deeper, such as an uninstaller or a helper, is not what the file is for. The one that was asked for may lie anywhere.
        let top = wanted.map(\.0.depth).min()
        return try wanted.filter { $0.0.depth == top }.map { try AppVersion(file: file, found: $0.0, info: $0.1) }
    }

    static func checkOne(_ all: [AppVersion], _ ids: [String], _ place: URL) throws {
        let different = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard ids.isEmpty, different.count > 1 else { return }
        let list = different.values.sorted { $0.id < $1.id }.map { "\($0.id) (\($0.file.lastPathComponent))" }.joined(separator: ", ")
        throw ViyError(.testStep, "\(place.path) has different applications: \(list). Say which one is meant, or all of them if the identifier has changed: of: \"\(all[0].id)\".")
    }

    /// `1.9` is older than `1.10`, and `2.0b1` older than `2.0`.
    public func isOlder(than version: String) -> Bool { VersionOrder.compare(self.version, version) == .orderedAscending }

    static func inOrder(_ a: AppVersion, _ b: AppVersion) -> Bool {
        switch VersionOrder.compare(a.version, b.version) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: VersionOrder.compare(a.build, b.build) == .orderedAscending
        }
    }
    static func isSame(_ a: AppVersion, _ b: AppVersion) -> Bool { a.id == b.id && !inOrder(a, b) && !inOrder(b, a) }

    /// Of files with the same version the first is taken: one for this processor, and without an installer.
    fileprivate var preference: (Int, Int, String) {
        let arm = Bundle(url: app)?.executableArchitectures?.contains(NSNumber(value: NSBundleExecutableArchitectureARM64)) ?? true
        return (arm ? 0 : 1, installer == nil ? 0 : 1, file.path)
    }
}

/// The versions of an application in a folder, from the oldest to the newest. They can be the arguments of a test:
/// `@Test(arguments: try AppVersions(in: releases).last(3))`.
public struct AppVersions: RandomAccessCollection, Sendable {
    private let all: [AppVersion]
    public var startIndex: Int { all.startIndex }
    public var endIndex: Int { all.endIndex }
    public subscript(i: Int) -> AppVersion { all[i] }

    /// Looks for `.app`, `.zip`, `.dmg` and `.pkg` in the folder and in the folders inside. An archive without an application is left out.
    /// `ids`, bundle identifiers, are needed only when there are several applications, or when the identifier has changed since. `say` hears
    /// what was left out.
    package init(in folder: URL, _ ids: [String], _ archives: Archives, say: (String) -> Void) throws {
        let files = try Self.files(folder)
        var found: [AppVersion] = []
        for file in files {
            let here = try AppVersion.read(file, ids, archives)
            if here.isEmpty { say("no application\(ids.isEmpty ? "" : " " + ids.joined(separator: " or ")) in \(file.lastPathComponent), left out") }
            found += here
        }
        // A test without arguments runs not once and passes.
        guard !found.isEmpty else { throw ViyError(.testStep, "There is no version of \(ids.isEmpty ? "an application" : ids.joined(separator: " or ")) in \(folder.path): looked for .app, .zip, .dmg and .pkg, found \(files.count).") }
        try AppVersion.checkOne(found, ids, folder)
        var kept: [AppVersion] = []
        for v in found.sorted(by: { $0.preference < $1.preference }) {
            if let same = kept.first(where: { AppVersion.isSame($0, v) }) { say("\(v.file.lastPathComponent) is \(v) too, taking \(same.file.lastPathComponent)") } else { kept.append(v) }
        }
        all = kept.sorted(by: AppVersion.inOrder)
    }

    public var oldest: AppVersion { all[0] }
    public var newest: AppVersion { all[all.count - 1] }
    /// The newest of them; all, if there are not so many.
    public func last(_ n: Int) -> [AppVersion] { all.suffix(n) }

    private static func files(_ folder: URL) throws -> [URL] {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { throw ViyError(.testStep, "There is no folder \(folder.path) with versions of the application.") }
        return Archives.bundles(folder, Archives.kinds.union(["app"])).map(\.url)
    }
}

/// Compares versions as people write them.
package enum VersionOrder {
    private enum Part: Equatable { case number(String), word(String) }

    /// Numbers and words; what stands between them says nothing. After a plus there is only a note.
    private static func parts(_ text: String) -> [Part] {
        var out: [Part] = [], now = ""
        func end() {
            guard let c = now.first else { return }
            out.append(c.isNumber ? .number(String(now.drop { $0 == "0" })) : .word(now)); now = ""
        }
        for c in text.lowercased().prefix(while: { $0 != "+" }) {
            guard c.isASCII, c.isNumber || c.isLetter else { end(); continue }
            if let last = now.last, last.isNumber != c.isNumber { end() }
            now.append(c)
        }
        end()
        if out.first == .word("v") { out.removeFirst() }
        return out
    }

    package static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let a = parts(a), b = parts(b)
        for i in 0..<max(a.count, b.count) {
            // 1.0 is 1.0.0, and a word makes it an earlier one: 2.0b1, 2.0-rc.1.
            switch (i < a.count ? a[i] : nil, i < b.count ? b[i] : nil) {
            case (.number(let x)?, .number(let y)?):
                if x != y { return x.count != y.count ? (x.count < y.count ? .orderedAscending : .orderedDescending) : (x < y ? .orderedAscending : .orderedDescending) }
            case (.word(let x)?, .word(let y)?): if x != y { return x < y ? .orderedAscending : .orderedDescending }
            case (.word?, _): return .orderedAscending
            case (_, .word?): return .orderedDescending
            case (.number(let x)?, nil): if !x.isEmpty { return .orderedDescending }
            case (nil, .number(let y)?): if !y.isEmpty { return .orderedAscending }
            case (nil, nil): break
            }
        }
        return .orderedSame
    }
}

/// What macOS knows an application by.
public struct AppSignature: Codable, Hashable, Sendable {
    /// Of the certificate; nil without one.
    public let team: String?
    /// The code directory hash, another one for each build. Nil when there is no signature.
    public let hash: String?
    /// The designated requirement: macOS remembers it with a permission, and gives the permission to whatever meets it.
    public let requirement: String?
    /// Signed without a certificate.
    public let isAdHoc: Bool

    package init(_ bundle: URL) {
        var code: SecStaticCode?, info: CFDictionary?, wish: SecRequirement?, text: CFString?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess, let info = info as? [CFString: Any], let hash = info[kSecCodeInfoUnique] as? Data else {
            team = nil; hash = nil; requirement = nil; isAdHoc = false; return
        }
        team = info[kSecCodeInfoTeamIdentifier] as? String
        self.hash = hash.map { String(format: "%02x", $0) }.joined()
        isAdHoc = (info[kSecCodeInfoFlags] as? UInt32 ?? 0) & SecCodeSignatureFlags.adhoc.rawValue != 0
        if SecCodeCopyDesignatedRequirement(code, [], &wish) == errSecSuccess, let wish, SecRequirementCopyString(wish, [], &text) == errSecSuccess { requirement = text as String? } else { requirement = nil }
    }
}

extension AppVersion {
    /// Why permissions given to the older version, and what it keeps in the Keychain, are not for this one; nil when macOS takes it for the
    /// same application. Needs no VM.
    public func permissionsLost(since old: AppVersion) -> String? {
        guard old.id == id else { return "the identifier is \(id) now, and was \(old.id): for macOS this is another application" }
        guard let known = old.signature.requirement else { return "\(old) is not signed, so macOS can't know it again" }
        guard signature.hash != nil else { return "\(self) is not signed" }
        var code: SecStaticCode?, wish: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code, SecRequirementCreateWithString(known as CFString, [], &wish) == errSecSuccess else { return "its signature could not be read" }
        let status = SecStaticCodeCheckValidity(code, [], wish)
        if status == errSecSuccess { return nil }
        guard status == errSecCSReqFailed else { return "the signature of \(self) is broken: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")" }
        if known.hasPrefix("cdhash ") { return "\(old) was signed without a certificate, so macOS knows only that one build" }
        return "\(self) does not meet what macOS remembers of \(old): \(known)" + (old.signature.team == signature.team ? "" : ". The team was \(old.signature.team ?? "none") and is \(signature.team ?? "none")")
    }
}

/// Finds applications in archives on this Mac. What was unpacked is kept until the archive changes or goes.
package struct Archives: Sendable {
    static let kinds: Set = ["zip", "dmg", "pkg"]
    /// Beside the images, because that disk has room.
    package static let shared = Archives(folder: Home.current().url.appending(path: "unpacked"))
    package let folder: URL
    package init(folder: URL) { self.folder = folder }

    struct Found { var app: URL, installer: URL?, path: String, depth: Int }
    private struct Note: Codable { var file, key: String }

    /// All in the file, the outermost first.
    func applications(in file: URL, depth: Int = 0) throws -> [Found] {
        switch file.pathExtension {
        case "app": return [Found(app: file, installer: nil, path: "/Applications/\(file.lastPathComponent)", depth: depth)]
        case "pkg": return try installed(by: file, unpacked(file)).map { Found(app: $0.app, installer: file, path: $0.path, depth: depth + $0.depth) }
        case "zip", "dmg":
            let inside = try Self.bundles(unpacked(file), ["app"])
            guard inside.isEmpty, depth < 2 else { return inside.map { Found(app: $0.url, installer: nil, path: "/Applications/\($0.url.lastPathComponent)", depth: depth + $0.depth) } }
            // An archive in an archive: a disk image with an installer is the usual one.
            return try Self.bundles(unpacked(file), Self.kinds).flatMap { try applications(in: $0.url, depth: depth + 1) }
        default: throw ViyError(.testStep, "\(file.path) is no .app, .zip, .dmg or .pkg.")
        }
    }

    /// Files with these endings, not those inside of an application, by their paths in the folder.
    fileprivate static func bundles(_ folder: URL, _ kinds: Set<String>) -> [(url: URL, path: String, depth: Int)] {
        var out: [(url: URL, path: String, depth: Int)] = []
        // By paths: the URLs of an enumerator may begin otherwise than the folder, with /private.
        let walk = FileManager.default.enumerator(atPath: folder.path)
        while let path = walk?.nextObject() as? String {
            let url = folder.appending(path: path), type = walk?.fileAttributes?[.type] as? FileAttributeType, isOther = url.lastPathComponent.hasPrefix(".") || url.lastPathComponent == "__MACOSX"
            // A folder called .zip is no archive, and it may hold links.
            let fits = type == .typeDirectory ? ["app", "pkg"].contains(url.pathExtension) : type == .typeRegular && url.pathExtension != "app"
            if !isOther, fits, kinds.contains(url.pathExtension) { out.append((url, path, walk?.level ?? 1)) }
            // Only for a folder: after a file it would leave out the folder that comes next.
            if type == .typeDirectory, isOther || ["app", "pkg"].contains(url.pathExtension) { walk?.skipDescendants() }
        }
        return out.sorted { ($0.depth, $0.path) < ($1.depth, $1.path) }
    }

    /// Applications of a package that is taken apart, with the place where the installer puts each.
    private func installed(by file: URL, _ folder: URL) throws -> [(app: URL, path: String, depth: Int)] {
        var out: [(app: URL, path: String, depth: Int)] = []
        let parts = [folder] + ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "pkg" }.sorted { $0.path < $1.path }
        for part in parts {
            guard let text = try? Data(contentsOf: part.appending(path: "PackageInfo")), let info = try? XMLDocument(data: text, options: [.nodeLoadExternalEntitiesNever]).rootElement() else { continue }
            let place = URL(filePath: info.attribute(forName: "install-location")?.stringValue ?? "/"), files = part.appending(path: "Payload")
            // The package may hold what is inside of the application, and name the application only as its place.
            if place.pathExtension == "app", Self.exists(files.appending(path: "Contents/Info.plist")) { out.append((files, place.path, place.pathComponents.count)); continue }
            for b in Self.bundles(files, ["app"]) {
                let path = place.appending(path: b.path).standardizedFileURL
                out.append((b.url, path.path, path.pathComponents.count))
            }
        }
        return out.sorted { ($0.depth, $0.path) < ($1.depth, $1.path) }
    }

    private static func exists(_ f: URL) -> Bool { FileManager.default.fileExists(atPath: f.path) }

    // MARK: Unpacking

    /// Changes with the file.
    private static func key(_ file: URL) throws -> String {
        let a = try FileManager.default.attributesOfItem(atPath: file.path)
        let words = [file.path, "\(a[.size] ?? 0)", "\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)", "\(a[.systemFileNumber] ?? 0)"].joined(separator: "\n")
        return SHA256.hash(data: Data(words.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func unpacked(_ file: URL) throws -> URL {
        let file = file.resolvingSymlinksInPath().standardizedFileURL, files = FileManager.default
        let key = try Self.key(file), entry = folder.appending(path: key), inside = entry.appending(path: "files")
        if Self.exists(entry) { return inside }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        sweep()
        // Under its own name only when it is whole; another process may do the same now.
        let half = folder.appending(path: ".half-\(UUID().uuidString)")
        defer { try? files.removeItem(at: half) }
        try files.createDirectory(at: half, withIntermediateDirectories: false)
        do { try Self.unpack(file, to: half.appending(path: "files")) } catch let e as ViyError { throw ViyError(.testStep, "\(file.path) can't be unpacked: \(e.message)") }
        try JSONEncoder().encode(Note(file: file.path, key: key)).write(to: half.appending(path: "note.json"))
        do { try files.moveItem(at: half, to: entry) } catch { guard Self.exists(entry) else { throw error } }
        return inside
    }

    /// Removes what belongs to archives that have changed or gone; not what is new, for other tests may use it.
    private func sweep() {
        for entry in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            guard let made = try? entry.resourceValues(forKeys: [.creationDateKey]).creationDate, made < Date().addingTimeInterval(-86400) else { continue }
            let note = (try? Data(contentsOf: entry.appending(path: "note.json"))).flatMap { try? JSONDecoder().decode(Note.self, from: $0) }
            if let note, (try? Self.key(URL(filePath: note.file))) == note.key { continue }
            try? FileManager.default.removeItem(at: entry)
        }
    }

    private static func unpack(_ file: URL, to new: URL) throws {
        switch file.pathExtension {
        case "zip": try run("/usr/bin/ditto", "-x", "-k", file.path, new.path)
        // Takes it apart; its scripts are only files here.
        case "pkg": try run("/usr/sbin/pkgutil", "--expand-full", file.path, new.path)
        default:
            // For both macOS would ask the person at this Mac.
            let locked = try plist(run("/usr/bin/hdiutil", "isencrypted", "-plist", file.path))["encrypted"] as? Bool
            guard locked != true else { throw ViyError(.testStep, "the disk image has a password. Unpack it yourself, and give the application in it.") }
            let about = try plist(run("/usr/bin/hdiutil", "imageinfo", "-plist", file.path))["Properties"] as? [String: Any]
            guard about?["Software License Agreement"] as? Bool != true else { throw ViyError(.testStep, "the disk image shows a licence to agree to. Unpack it yourself, and give the application in it.") }
            // Not beside the images: on an APFS disk that ignores owners, as external ones do, macOS mounts nothing ("Permission denied", 27.4).
            let mount = FileManager.default.temporaryDirectory.appending(path: "viy-disk-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
            defer { rmdir(mount.path) }
            try run("/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, file.path)
            defer { if (try? run("/usr/bin/hdiutil", "detach", mount.path)) == nil { _ = try? run("/usr/bin/hdiutil", "detach", "-force", mount.path) } }
            try FileManager.default.createDirectory(at: new, withIntermediateDirectories: false)
            // Each into a folder of its own, still in this order: a path of the image could lead through a link that was copied before.
            for (n, b) in bundles(mount, kinds.union(["app"])).enumerated() {
                let place = new.appending(path: String(format: "%05d", n)), to = place.appending(path: b.url.lastPathComponent)
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: false)
                try run("/usr/bin/ditto", b.url.path, to.path)
            }
        }
    }

    private static func plist(_ d: Data) -> [String: Any] { (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] ?? [:] }

    /// Runs a program of macOS on this Mac.
    @discardableResult
    package static func run(_ program: String, _ arguments: String...) throws -> Data {
        let p = Process(), out = Pipe(), said = FileManager.default.temporaryDirectory.appending(path: "viy-\(UUID().uuidString).txt")
        // Into a file: a full second pipe would stop the program while we read the first.
        guard FileManager.default.createFile(atPath: said.path, contents: nil) else { throw ViyError(.testStep, "\(said.path) can't be written") }
        defer { try? FileManager.default.removeItem(at: said) }
        p.executableURL = URL(filePath: program); p.arguments = arguments; p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = try FileHandle(forWritingTo: said)
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            // hdiutil of macOS 27 says before anything else that there is a newer program.
            let why = ((try? String(contentsOf: said, encoding: .utf8)) ?? "").split(separator: "\n").filter { !$0.contains(" is deprecated") }.joined(separator: "\n")
            throw ViyError(.testStep, "\(URL(filePath: program).lastPathComponent) ended with \(p.terminationStatus)\(why.isEmpty ? "" : ": \(why.prefix(300))")")
        }
        return data
    }
}
