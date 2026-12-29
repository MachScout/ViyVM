import Foundation
import ViyProtocol

/// Holds what a request needs against the rules.
public struct Judge: Sendable {
    public enum Verdict: Equatable, Sendable {
        case allow, deny
        /// A person decides; an answer for longer than once would allow this.
        case ask(Grant)
        /// It would change files of ViyVM itself, the rules among them. No rule allows that.
        case ownFiles
    }
    public let policy: Policy
    /// Allowed until the VM stops.
    public var run: Set<Grant>
    /// Places that no tool may write to.
    let protected: [HostPath]
    public init(_ policy: Policy, run: Set<Grant> = [], protected: [HostPath] = []) { self.policy = policy; self.run = run; self.protected = protected }

    /// With the place where a file really lies, whenever that mattered.
    public func judge(_ n: Need) throws -> (verdict: Verdict, place: HostPath?) {
        if n.kind == .builds, let f = n.file {
            let place = try HostPath(f.path)
            return (settle(policy.decision(.builds), [Grant(.builds, place.path)]), place)
        }
        if let f = n.file { return try judge(f) }
        guard n.kind == .accounts else { return (settle(policy.decision(n.kind), [Grant(n.kind)]), nil) }
        let names = n.accounts ?? [], rule = policy.decision(account: names)
        switch n.place {
        case .unknown: return (rule == .ask ? .ask(Grant(.accounts, names.first)) : settle(rule, []), nil)
        case .at(let place): return (settle(rule, names.map { Grant(account: $0, at: place) }), nil)
        case nil: return (settle(rule, names.map { Grant(.accounts, $0) }), nil)
        }
    }

    private func judge(_ f: FileUse) throws -> (verdict: Verdict, place: HostPath?) {
        let rule = policy.decision(.files)
        if !f.writes, rule == .allow { return (.allow, nil) }
        let place = try HostPath(f.path)
        if f.canChange(protected, place) { return (.ownFiles, place) }
        if rule == .allow || f.isInside(policy.folders, place) { return (.allow, place) }
        return (settle(rule, [Grant(.files, Self.words(f, place))]), place)
    }

    /// Replacing is more than writing a new file, so one is not allowed with the other.
    private static func words(_ f: FileUse, _ p: HostPath) -> String { "\(f.writes ? f.replaces ? "replace" : "write" : "read") \(p.path)" }

    private func settle(_ rule: Decision, _ grants: [Grant]) -> Verdict {
        switch rule {
        case .allow: .allow
        case .deny: .deny
        case .ask: grants.contains { run.contains($0) || policy.always.contains($0) } ? .allow : .ask(grants.first ?? Grant(.system))
        }
    }
}
