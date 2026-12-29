import Foundation
import ViyProtocol

/// How many tokens a call costs, as far as the journal can tell: it knows characters and sizes of pictures. This is the only place with the rule.
///
/// Measured on 2026-12-25 on two real runs with Claude Sonnet 5.6, see docs/results/usage.md. Other models cut text in other ways, so it stays an estimate.
/// The rule for pictures is the one of Anthropic for Claude 4.7 and later: https://platform.claude.com/docs/en/build-with-claude/vision
public enum TokenEstimate {
    /// JSON, lists of elements and coordinates are cut finer than prose, of which one token holds about four characters.
    static let charactersInToken = 2.0
    /// What stands around the arguments of each call and around each answer.
    static let aroundCall = 75, aroundAnswer = 45
    static let patch = 28.0, longestEdge = 2576.0, mostInPicture = 4784

    static func text(_ characters: Int) -> Int { Int((Double(characters) / charactersInToken).rounded(.up)) }
    static func picture(_ p: JournalSize.Picture) -> Int {
        let w = Double(p.width), h = Double(p.height), scale = min(1, longestEdge / max(w, h, 1))
        return min(Int((w * scale / patch).rounded(.up) * (h * scale / patch).rounded(.up)), mostInPicture)
    }
    static func pictures(_ s: JournalSize?) -> Int { (s?.pictures ?? []).reduce(0) { $0 + picture($1) } }
    static func written(_ s: JournalSize?) -> Int { aroundCall + text(s?.asked ?? 0) }
    static func answer(_ s: JournalSize?) -> Int { aroundAnswer + text(s?.text ?? 0) + pictures(s) }

    /// Which request of the model each call belongs to, counted from 0; `calls` are sorted by time.
    static func requests(_ calls: [JournalEntry]) -> [Int] {
        var end: Double?, n = 0
        let before = calls.map { c in defer { end = max(end ?? c.end, c.end) }; return end.map { c.time - $0 } ?? 0 }, pause = pauseOfModel(before)
        return before.map { if $0 > pause { n += 1 }; return n }
    }
    /// Calls of one answer of the model follow each other almost at once; for a new one it needs longer than half of what is usual in this run.
    /// One model needs 3 seconds and another 1, so there is no number for all. Measured in docs/results/live-checks.md.
    static func pauseOfModel(_ pauses: [Double]) -> Double {
        let long = pauses.filter { $0 > 0.3 }.sorted()
        return long.count < 10 ? 1.5 : min(1.5, max(0.4, long[long.count / 2] / 2))
    }
}
