import Foundation
import ViyProtocol

/// What a crash report of macOS says: a line of JSON about the report, then JSON about the crash.
public struct CrashReport: Equatable, Sendable {
    public var app: AppInfo
    public var path: String
    public var cause: String

    private struct Head: Decodable { var app_name, name, bundleID, bug_type: String? }
    private struct Body: Decodable {
        struct Exception: Decodable { var type, signal: String? }
        struct End: Decodable { var indicator: String?; var reasons: [String]? }
        var pid: Int32?
        var procName, procPath: String?
        var exception: Exception?
        var termination: End?
        /// What the program itself said, such as `Fatal error: …`, by library.
        var asi: [String: [String]]?
    }
    private static let crash = "309"

    /// Nil when it is about something else than a crash. Throws while the report is not written to its end.
    public init?(_ data: Data) throws {
        let parts = data.split(separator: UInt8(ascii: "\n"), maxSplits: 1)
        guard let first = parts.first else { throw CocoaError(.fileReadCorruptFile) }
        let head = try JSONDecoder().decode(Head.self, from: first)
        guard head.bug_type == Self.crash else { return nil }
        guard parts.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
        let b = try JSONDecoder().decode(Body.self, from: parts[1])
        path = b.procPath ?? ""
        app = AppInfo(pid: b.pid ?? 0, name: head.app_name ?? head.name ?? b.procName ?? "?", bundleID: head.bundleID.flatMap { $0.isEmpty ? nil : $0 })
        let kind = [b.exception?.type, b.exception?.signal.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        let words = (b.asi ?? [:]).sorted { $0.key < $1.key }.flatMap(\.value) + (b.termination?.reasons ?? [])
        let told = words.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " / ")
        let why = told.isEmpty ? b.termination?.indicator ?? "" : told.count > 300 ? told.prefix(300) + "…" : told
        cause = [kind, why].filter { !$0.isEmpty }.joined(separator: ": ")
    }

    /// Parts of macOS crash too, and nobody here can do anything about them; the applications that come with it are worked with.
    public var isOfUser: Bool { !path.isEmpty && (!UserApplication.isOfMacOS(path) || path.contains("/System/Applications/")) }

    public func event(file: String) -> GuestEvent { GuestEvent(.appCrashed, source: .diff, app: app, details: (cause.isEmpty ? "" : cause + "; ") + "report: \(file)") }
}

/// Finds new reports in a folder. Those that are there at the first look that succeeds are old.
public struct CrashFolder {
    /// How many looks a report may take to be whole.
    static let patience = 20
    private let folder: String
    private var known: Set<String>?
    private let list: (String) throws -> [String]
    private var unfinished: [String: Int] = [:]

    public init(_ folder: String) { self.init(folder, list: FileManager.default.contentsOfDirectory(atPath:)) }
    init(_ folder: String, list: @escaping (String) throws -> [String]) { self.folder = folder; self.list = list; known = reports() }

    /// Nil when the folder can't be read now.
    private func reports() -> Set<String>? {
        do { return Set(try list(folder).filter { $0.hasSuffix(".ips") && !$0.hasPrefix(".") }) }
        // No folder yet is no reports: the first crash makes it.
        catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { return [] } catch { return nil }
    }

    public mutating func look() -> [GuestEvent] {
        // Taken for an empty folder, a failed look would make every old report a new one.
        guard let now = reports() else { return [] }
        guard var known else { known = now; return [] }
        var out: [GuestEvent] = []
        for name in now.subtracting(known).sorted() {
            let path = folder + "/" + name
            do {
                if let r = try CrashReport(Data(contentsOf: URL(filePath: path))), r.isOfUser { out.append(r.event(file: path)) }
            } catch {
                unfinished[name, default: 0] += 1
                if unfinished[name]! < Self.patience { continue }
            }
            known.insert(name); unfinished[name] = nil
        }
        // Read ones are put away after a while; the names have the time in them and don't come back.
        known.formIntersection(now); unfinished = unfinished.filter { now.contains($0.key) }
        self.known = known
        return out
    }
}
