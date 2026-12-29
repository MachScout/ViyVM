import Foundation
import SQLite3
import ViyProtocol

/// Databases of macOS. They are opened for reading only, and nothing is ever written there.
enum Databases {
    /// Rows as texts.
    static func rows(_ path: String, _ question: String) throws -> [[String]] {
        var db: OpaquePointer?, ask: OpaquePointer?
        defer { sqlite3_finalize(ask); sqlite3_close(db) }
        var c = URLComponents(); c.scheme = "file"; c.path = path; c.queryItems = [URLQueryItem(name: "mode", value: "ro")]
        guard sqlite3_open_v2(c.string ?? "", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { throw Unreadable(String(cString: sqlite3_errmsg(db))) }
        sqlite3_busy_timeout(db, 2000)
        guard sqlite3_prepare_v2(db, question, -1, &ask, nil) == SQLITE_OK else { throw Unreadable(String(cString: sqlite3_errmsg(db))) }
        var out: [[String]] = []
        while true {
            switch sqlite3_step(ask) {
            case SQLITE_ROW: out.append((0..<sqlite3_column_count(ask)).map { i in sqlite3_column_text(ask, i).map { String(cString: $0) } ?? "" })
            case SQLITE_DONE: return out
            default: throw Unreadable(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    // MARK: Permissions

    @Sendable static func permissions(_ s: SystemSource) throws -> [SystemItem] {
        let own = "/Library/Application Support/com.apple.TCC/TCC.db"
        return try permissions(system: own, user: s.home.map { $0 + own })
    }
    static func permissions(system: String, user: String?) throws -> [SystemItem] {
        // Both or nothing: half of a list would look like a whole one.
        try [(system, ""), user.map { ($0, " (user)") }].compactMap { $0 }.flatMap { path, note -> [SystemItem] in
            if !note.isEmpty, access(path, F_OK) != 0, errno == ENOENT { return [] }
            // `auth_value` since macOS 11: 0 denied, 1 unknown, 2 allowed, 3 limited.
            do {
                return try rows(path, "SELECT service, client, auth_value, indirect_object_identifier FROM access ORDER BY service, client").map { r in
                    let to = r[3].isEmpty || r[3] == "UNUSED" ? "" : " → \(r[3])"
                    return SystemItem("\(r[0].replacingOccurrences(of: "kTCCService", with: "")) \(r[1])\(to)\(note)", ["answer": ["0": "denied", "1": "not decided", "2": "allowed", "3": "limited"][r[2]] ?? r[2]])
                }
            } catch let e as Unreadable { throw Unreadable("macOS lets only programs with Full Disk Access read them (\(e.why))") }
        }
    }

    // MARK: Rights

    /// Tables as in the published source of `authd`; an unknown form is told as unknown.
    @Sendable static func rights(_ s: SystemSource) throws -> [SystemItem] { try rights("/private/var/db/auth.db") }
    static func rights(_ path: String) throws -> [SystemItem] {
        func lists(_ q: String) throws -> [String: [String]] { try rows(path, q).reduce(into: [:]) { $0[$1[0], default: []].append($1[1]) } }
        let steps = try lists("SELECT m.r_id, k.plugin || ':' || k.param || CASE k.privileged WHEN 1 THEN ',privileged' ELSE '' END FROM mechanisms_map m JOIN mechanisms k ON k.id = m.m_id ORDER BY m.r_id, m.ord")
        let rules = try lists("SELECT m.r_id, r.name FROM delegates_map m JOIN rules r ON r.id = m.d_id ORDER BY m.r_id, m.ord")
        return try rows(path, "SELECT id, name, class, \"group\" FROM rules ORDER BY name").map { r in
            SystemItem(r[1], ["kind": ["1": "user", "2": "rule", "3": "mechanisms", "4": "allow", "5": "deny"][r[2]] ?? r[2], "group": r[3].isEmpty ? nil : r[3],
                              "steps": steps[r[0]]?.joined(separator: " "), "rules": rules[r[0]]?.joined(separator: " ")])
        }
    }
}
