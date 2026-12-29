import Foundation
import ViyProtocol

/// The marks in the VM. They are on its disk, so an image and its copies have them too. Only root can read them.
struct MarkStore: Sendable {
    /// One is a few megabytes. The oldest go when there are more.
    static let most = 20
    var folder = "/private/var/db/com.machscout.viyvm.system-marks"

    static func check(_ name: String) throws {
        guard !name.isEmpty, name.utf8.count <= 100, !name.hasPrefix("."), name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) else {
            throw ViyError(.badRequest, "\"\(name)\" can't be the name of a mark.", hint: "Letters, digits, and - _ . in it, up to 100.")
        }
    }
    private func path(_ name: String) -> String { folder + "/" + name + ".mark" }

    /// Tells which older ones had to go.
    func save(_ s: SystemSnapshot) throws -> [String] {
        try Self.check(s.rest.name)
        let files = FileManager.default, data = try s.packed(), new = folder + "/.new-\(UUID().uuidString)"
        try files.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Under another name at first, so that a mark is always a whole one.
        guard files.createFile(atPath: new, contents: data, attributes: [.posixPermissions: 0o600]) else { throw ViyError(.internalError, "The mark could not be written in the VM.", hint: "Is its disk full?") }
        guard rename(new, path(s.rest.name)) == 0 else { let e = errno; try? files.removeItem(atPath: new); throw ViyError(.internalError, "The mark could not be written: \(String(cString: strerror(e))).") }
        Disk.settle(path(s.rest.name))
        let old = list().sorted { $0.date > $1.date }.dropFirst(Self.most).map(\.name)
        old.forEach { try? files.removeItem(atPath: path($0)) }
        return old
    }

    func open(_ name: String) throws -> SystemSnapshot {
        try Self.check(name)
        guard let d = FileManager.default.contents(atPath: path(name)) else {
            let all = list().map(\.name)
            throw ViyError(.markNotFound, "This VM has no mark \"\(name)\".", hint: all.isEmpty ? "Make one before the change: viy system mark <vm>" : "It has: \(all.joined(separator: ", ")).")
        }
        return try SystemSnapshot(packed: d)
    }

    /// The oldest first.
    func list() -> [SystemMarkInfo] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".mark") && !$0.hasPrefix(".") }.compactMap { n in
            FileManager.default.contents(atPath: folder + "/" + n).flatMap { try? SystemSnapshot.rest(of: $0).info }
        }.sorted { ($0.date, $0.name) < ($1.date, $1.name) }
    }
}
