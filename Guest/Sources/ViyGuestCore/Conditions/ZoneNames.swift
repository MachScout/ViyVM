import Foundation
import ViyProtocol

/// Time zones by the files that macOS has of them.
public enum ZoneNames {
    public static let folder = "/var/db/timezone/zoneinfo"
    /// New names that an older macOS may not have yet, with the one it knows.
    private static let older = ["Europe/Kyiv": "Europe/Kiev"]

    /// From `/var/db/timezone/zoneinfo/Europe/Kyiv`.
    public static func name(ofLink path: String) -> String? {
        guard let r = path.range(of: "/zoneinfo/", options: .backwards), r.upperBound < path.endIndex else { return nil }
        return String(path[r.upperBound...])
    }

    /// The name by which this macOS knows a zone.
    public static func find(_ wanted: String, in folder: String = folder) throws -> String {
        func isThere(_ n: String) -> Bool { var dir: ObjCBool = false; return FileManager.default.fileExists(atPath: folder + "/" + n, isDirectory: &dir) && !dir.boolValue }
        // The disk does not tell capital letters apart, and programs compare the names.
        let all = (FileManager.default.enumerator(atPath: folder)?.allObjects as? [String] ?? []).filter { !$0.hasPrefix("posix") && !$0.hasPrefix("right") && $0.first?.isUppercase == true && !$0.contains(".") }
        func same(_ n: String) -> String? { all.first { $0.lowercased() == n.lowercased() } }
        if let n = same(wanted), isThere(n) { return n }
        if let n = older[wanted], isThere(n) { return n }
        guard !all.isEmpty else { throw ViyError(.internalError, "macOS in the VM has no list of time zones in \(folder).") }
        let city = wanted.split(separator: "/").last.map { $0.lowercased() } ?? "", near = all.filter { isThere($0) && !city.isEmpty && $0.lowercased().contains(city) }.sorted().prefix(5)
        throw ViyError(.badRequest, "macOS in the VM has no time zone \"\(wanted)\".", hint: near.isEmpty ? "Write it like Europe/Kyiv." : "There are: \(near.joined(separator: ", ")).")
    }
}

/// What `systemsetup -getusingnetworktime` says: `Network Time: On`.
public enum NetworkTimeWords {
    public static func isOn(_ output: String) -> Bool? { output.firstMatch(of: /Network Time: (On|Off)/).map { $0.1 == "On" } }
}
