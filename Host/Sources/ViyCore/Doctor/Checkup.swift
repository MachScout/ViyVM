import Foundation
import Synchronization

/// What one check found: a sentence about how it is, and one about what to do.
public struct Finding: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case fine
        /// It works, but something may get in the way.
        case advice
        /// Something will not work until this is changed.
        case problem
        /// It could not be read.
        case unknown
    }
    public var name: String
    public var state: State
    public var text: String
    public var advice: String?
    public init(_ name: String, _ state: State, _ text: String, _ advice: String? = nil) { self.name = name; self.state = state; self.text = text; self.advice = advice }
}

/// One thing to look at. `look` reads and never changes anything.
public struct Check: Sendable {
    public let name: String
    let look: @Sendable () throws -> [Finding]
    init(_ name: String, _ look: @escaping @Sendable () throws -> [Finding]) { self.name = name; self.look = look }
}

public struct Checkup: Codable, Equatable, Sendable {
    /// False when there is a problem.
    public var ready: Bool
    public var version: String
    public var findings: [Finding]

    /// All checks at the same time, each in a thread of its own. One that fails or hangs is not known, and the others don't wait for it.
    public init(_ checks: [Check], limit: Double = 10) {
        let answers = Answers(), done = DispatchSemaphore(value: 0), end = DispatchTime.now() + limit
        for (i, c) in checks.enumerated() {
            Thread.detachNewThread {
                let found: [Finding]
                do { found = try c.look() } catch { found = [Finding(c.name, .unknown, "This could not be checked: \(error)")] }
                answers.all.withLock { $0[i] = found }
                done.signal()
            }
        }
        for _ in checks where done.wait(timeout: end) == .timedOut { break }
        let all = answers.all.withLock { $0 }
        findings = checks.enumerated().flatMap { i, c in all[i] ?? [Finding(c.name, .unknown, "This could not be checked: there was no answer in \(Int(limit.rounded(.up))) seconds.")] }
        version = viyVersion
        ready = !findings.contains { $0.state == .problem }
    }

    private final class Answers: Sendable { let all = Mutex<[Int: [Finding]]>([:]) }

    /// For people: what to do stands under what was found.
    public var lines: [String] {
        let wide = (findings.map(\.name.count).max() ?? 0) + 2
        func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: max(n, s.count), withPad: " ", startingAt: 0) }
        func count(_ s: Finding.State) -> Int { findings.count { $0.state == s } }
        let words: [Finding.State: String] = [.fine: "ok", .advice: "advice", .problem: "PROBLEM", .unknown: "not known"]
        let rows = findings.flatMap { f in
            [pad(words[f.state]!, 11) + pad(f.name, wide) + f.text] + (f.advice.map { [String(repeating: " ", count: 11 + wide) + "→ " + $0] } ?? [])
        }
        let problems = count(.problem), advice = count(.advice), unknown = count(.unknown)
        let rest = [advice > 0 ? "\(advice) with advice" : nil, unknown > 0 ? "\(unknown) not known" : nil].compactMap { $0 }.joined(separator: ", ")
        let sum = problems > 0 ? "\(problems) \(problems == 1 ? "problem" : "problems")" : "This Mac is ready for ViyVM"
        return rows + ["", sum + (rest.isEmpty ? "" : "; \(rest)") + "."]
    }
}
