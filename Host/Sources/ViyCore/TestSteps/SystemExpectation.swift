import Foundation
import ViyProtocol

/// A change that a test wants to see, or does not mind.
public struct SystemExpectation: Codable, Sendable, CustomStringConvertible {
    /// Nil: whatever happened to it.
    let kind: SystemChange.Kind?, area: SystemArea, id: String
    /// A path, a label, an identifier or a name, as the change has it; `*` stands for anything. A folder means everything in it too.
    public static func added(_ area: SystemArea, _ id: String) -> Self { .init(kind: .added, area: area, id: id) }
    public static func removed(_ area: SystemArea, _ id: String) -> Self { .init(kind: .removed, area: area, id: id) }
    public static func changed(_ area: SystemArea, _ id: String) -> Self { .init(kind: .changed, area: area, id: id) }
    /// Whatever happened to it. `*` for a whole area.
    public static func any(_ area: SystemArea, _ id: String) -> Self { .init(kind: nil, area: area, id: id) }
    public var description: String { "\(kind?.rawValue ?? "changed in any way") in \(area.words): \(id)" }

    private static func fits(_ pattern: String, _ text: String) -> Bool {
        if !pattern.contains("*") { return pattern == text }
        // Not fnmatch: brackets and question marks may be in a name.
        let parts = pattern.components(separatedBy: "*")
        guard text.hasPrefix(parts[0]), text.count >= parts[0].count + parts.last!.count, text.hasSuffix(parts.last!) else { return false }
        var rest = text.dropFirst(parts[0].count).dropLast(parts.last!.count)
        for p in parts.dropFirst().dropLast() where !p.isEmpty { guard let r = rest.range(of: p) else { return false }; rest = rest[r.upperBound...] }
        return true
    }
    /// This very thing.
    package func means(_ c: SystemChange) -> Bool {
        guard c.area == area, kind == nil || c.kind == kind else { return false }
        // Certificates have a part of their hash behind the name, and items of one person that person.
        return Self.fits(id, c.id) || area != .files && (c.facts["name"].map { Self.fits(id, $0) } == true || c.id.range(of: " (", options: .backwards).map { Self.fits(id, String(c.id[..<$0.lowerBound])) } == true)
    }
    /// It, or something in it.
    package func covers(_ c: SystemChange) -> Bool {
        if means(c) { return true }
        guard c.area == area, area == .files, kind == nil || c.kind == kind else { return false }
        var path = c.id
        while let slash = path.lastIndex(of: "/"), slash > path.startIndex { path = String(path[..<slash]); if Self.fits(id, path) { return true } }
        return false
    }

    /// What is not as it should be; empty when all is right. `others` nil: other changes don't matter.
    package static func problems(_ a: SystemChanges, wanted: [SystemExpectation], others allowed: [SystemExpectation]?, unknown tolerated: Set<SystemArea>) -> [String] {
        var out = wanted.filter { w in !a.changes.contains(where: w.means) }.map { w in
            // Nobody knows is not the same as it did not happen.
            if let u = a.unknown.first(where: { $0.area == w.area }) { return "Nobody can tell whether this was \(w): \(u.why)" }
            let near = a.changes.filter { $0.area == w.area }
            return "Not \(w)" + (near.isEmpty ? "; nothing changed there" : "\n  There: " + SystemChange.folded(near).prefix(5).map(\.line).joined(separator: "\n         "))
        }
        guard let allowed else { return out }
        let rest = a.changes.filter { c in !(wanted + allowed).contains { $0.covers(c) } }
        if !rest.isEmpty {
            let short = SystemChange.folded(rest)
            out.append("Nobody expected (\(rest.count)):\n" + short.prefix(20).map { "  \($0.area.words): \($0.line)" }.joined(separator: "\n") + (short.count > 20 ? "\n  … and \(short.count - 20) more" : ""))
        }
        for u in a.unknown where !tolerated.contains(u.area) { out.append("Nobody can tell what changed in \(u.area.words): \(u.why)") }
        return out
    }
}
