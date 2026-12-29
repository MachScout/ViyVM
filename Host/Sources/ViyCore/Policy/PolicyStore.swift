import Foundation
import ViyProtocol

/// The rules lie in `policy.json`: in the folder of a VM or image for it alone, and next to the folders of all of them for new VMs.
/// It is not a part of `viy.json`, because the runner writes that one from its memory while the rules may change at any time.
extension Home {
    static let policyName = "policy.json"

    /// Rules of a VM or an image; of new VMs without a name.
    public func policy(_ name: String?) throws -> Policy { try Self.policy(in: name.map { try find($0).url } ?? url) }

    /// No file means no rules. One that can't be read is an error, never "everything is allowed".
    public static func policy(in folder: URL) throws -> Policy {
        let file = folder.appending(path: policyName)
        let data: Data
        do { data = try Data(contentsOf: file) } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            // Without the folder nobody knows what the rules are: its disk may be away. Only the usual home may not be made yet.
            guard folder.path == Home.defaultURL.path || FileManager.default.fileExists(atPath: folder.path) else { throw unreadable(file, "its folder is not there") }
            return Policy()
        } catch { throw unreadable(file, error.localizedDescription) }
        do { return try JSONDecoder().decode(Policy.self, from: data) } catch {
            let why = if case .dataCorrupted(let c)? = error as? DecodingError { c.debugDescription } else { "it is not made as it has to be" }
            throw unreadable(file, why)
        }
    }

    static func unreadable(_ file: URL, _ why: String) -> ViyError {
        ViyError(.notAllowed, "The rules for agents in \(file.path) can't be read, so nothing but looking is allowed: \(why)", hint: "Only the user can repair them, in ViyVM.app or with: viy policy")
    }

    static func save(_ p: Policy, in folder: URL) throws {
        let file = folder.appending(path: policyName)
        if p.isEmpty {
            guard unlink(file.path) == 0 || errno == ENOENT else { throw ViyError(.internalError, "Can't delete \(file.path): \(String(cString: strerror(errno))).") }
        } else { try VMBundle.encoder.encode(p).write(to: file, options: .atomic) }
    }

    /// Changes the rules, also while the VM runs: its runner reads them before each request of an agent.
    /// `anew` begins without the present ones, which helps when they can't be read.
    @discardableResult
    public func changePolicy(_ name: String?, anew: Bool = false, _ change: (inout Policy) throws -> Void) throws -> Policy {
        let folder = try name.map { try find($0).url } ?? url
        return try Self.changePolicy(in: folder, anew: anew, change)
    }

    @discardableResult
    public static func changePolicy(in folder: URL, anew: Bool = false, _ change: (inout Policy) throws -> Void) throws -> Policy {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The person in the app and an answer in the window of the VM may come at once. The folder itself is what both have.
        let gate = Darwin.open(folder.path, O_RDONLY | O_CLOEXEC)
        guard gate >= 0, flock(gate, LOCK_EX) == 0 else { throw ViyError(.internalError, "Can't lock \(folder.path): \(String(cString: strerror(errno))).") }
        defer { close(gate) }
        var p = anew ? Policy() : try policy(in: folder)
        let old = p
        try change(&p)
        if anew || p.rulesAlone != old.rulesAlone { p.changed = Date().timeIntervalSince1970 }
        if p != old || anew { try save(p, in: folder) }
        return p
    }

    // MARK: New VMs

    /// What a copy gets: the rules of what it is made from and those for new VMs, the stricter of both. Answers of the person were about the original.
    static func inherited(from source: URL, newVMs: Policy?) throws -> Policy {
        var p = try policy(in: source).rulesAlone
        if let newVMs { p = p.stricter(newVMs) }
        p[.make] = .allow
        return p
    }

    /// For a VM that is no copy, before it gets its place.
    public func giveNewRules(to folder: URL) throws { try Self.save(Self.inherited(from: folder, newVMs: policy(nil)), in: folder) }

    // MARK: What tools may not touch

    /// Files that decide what happens in VMs and what is known about it. Whoever writes them needs no permission any more.
    /// Films, pictures and records of packets may go into the folder `recordings`.
    public func protectedPlaces(support: URL = Home.defaultURL, programs: [URL] = Programs.own) throws -> [HostPath] {
        let own = ["images", "vms", "builds", "run", "journal", Self.policyName, "settings.json"].map { url.appending(path: $0) }
        return try (own + folders + [support.appending(path: "settings.json"), XcodeProject.folder(support), ShareList.file(support)] + programs).map { try HostPath($0.path) }
    }

    // MARK: Folders of a rule

    /// A folder as the rules keep it: its real place, without links.
    public static func ruleFolder(_ text: String) throws -> String {
        let path = URL(fileURLWithPath: (text as NSString).expandingTildeInPath).path, place = try HostPath(path)
        guard place.isFolder else { throw ViyError(.badRequest, "There is no folder \(path).", hint: "Rules can name only folders that exist.") }
        return place.path
    }
}

extension Programs {
    /// The programs that hold the rules up.
    public static var own: [URL] { [contents(here)?.deletingLastPathComponent() ?? viy] }
    /// The application, if this program is a part of one.
    public static var application: URL? { contents(here)?.deletingLastPathComponent() }
}
