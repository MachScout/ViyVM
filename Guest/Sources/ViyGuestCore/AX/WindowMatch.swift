import Foundation
import ViyProtocol

/// Finds the windows of Accessibility in the window list. A wrong match would give a window a foreign title,
/// so anything doubtful stays without one.
public enum WindowMatch {
    public struct Candidate: Sendable {
        /// Number from a private call; checked, not believed.
        public var number: UInt32?
        public var frame: Rect
        public init(number: UInt32?, frame: Rect) { self.number = number; self.frame = frame }
    }

    /// Ids of the listed windows of one application, nil where unclear.
    public static func ids(_ candidates: [Candidate], in listed: [WindowInfo]) -> [String?] {
        func same(_ a: Rect, _ b: Rect) -> Bool { abs(a.x - b.x) < 2 && abs(a.y - b.y) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2 }
        var out: [String?] = candidates.map { c in listed.first { "w\(c.number ?? 0)" == $0.id && same($0.frame, c.frame) }?.id }
        let taken = Set(out.compactMap { $0 })
        let free = listed.filter { !taken.contains($0.id) }
        for (i, c) in candidates.enumerated() where out[i] == nil {
            let fits = free.filter { same($0.frame, c.frame) }
            let rivals = candidates.enumerated().filter { out[$0.offset] == nil || $0.offset == i }.filter { same($0.element.frame, c.frame) }
            if fits.count == 1, rivals.count == 1 { out[i] = fits[0].id }
        }
        return out
    }
}
