import Foundation
import ViyProtocol

extension InputResult.Step {
    public var line: String {
        if let note { return "action \(action): \(note)" }
        let what: String
        if let still { what = still ? "the screen is still" : "the screen was still moving, went on" } else if let e = element ?? found?.element { what = e.line.told } else if let w = found?.window { what = w.line } else if let e = found?.event { what = e.line } else if let a = found?.app { what = a.name } else if let c = found?.command { what = c.line + (c.lastLines(1000).map { "; the end of its output:\n\($0)" } ?? "") } else if let t = found?.text {
            what = "text \"\(t.prefix(80))\"" + (found?.frame.map { " at \($0.line)" } ?? "")
        } else { what = "it is so" }
        return "action \(action), after \(seconds) s: \(what)"
    }
}

extension CommandState {
    /// `c1 runs since 5 s`, `c1 ended after 5 s with exit code 0`
    public var line: String {
        guard !running else { return "\(id) runs since \(seconds) s" }
        return "\(id) ended after \(seconds) s with exit code \(status ?? 0)" + (timedOut == true ? ", its time ran out" : stopped == true ? ", stopped" : "")
    }

    /// The end of what it wrote; nil when it wrote nothing.
    public func lastLines(_ limit: Int) -> String? {
        func end(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t.count > limit ? "…" + t.suffix(limit) : t
        }
        let parts = [end(output), end(errors).map { "errors: " + $0 }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

extension InputResult { public var lines: [String] { (steps ?? []).map(\.line) } }

extension [InputAction] {
    /// How long a client waits for the answer, in seconds. Typing goes at about 20 characters a second.
    public var patience: Double {
        reduce(60) { t, a in
            switch a {
            case .type(let s), .secret(let s, _): t + Double(s.count) / 5
            case .paste: t + 20
            case .chooseFile(let path, let ms): t + Double(path.count) / 5 + Double(Swift.max(0, ms ?? 5000)) / 1000 + 60
            case .wait(let ms): t + Double(Swift.max(0, ms)) / 1000
            // The last look may take a while longer than the time that was given.
            case .waitFor(_, let ms), .clickElement(_, _, _, _, let ms), .moveTo(_, let ms): t + Double(Swift.max(0, ms ?? 10_000)) / 1000 + 10
            default: t + 2
            }
        }
    }
}
