import Foundation
import ViyProtocol

extension InputAction {
    /// `click Button "Save"`, `key cmd+s`, `type "Alice"`
    public var words: String {
        func text(_ s: String) -> String { "\"\(s.replacing("\n", with: "⏎").prefix(60))\(s.count > 60 ? "…" : "")\"" }
        func click(_ button: Button, _ count: Int, _ modifiers: [String]) -> String { (modifiers + [button == .right ? "right-click" : count == 2 ? "double-click" : "click"]).joined(separator: "+") }
        return switch self {
        case .click(let x, let y, let button, let count, let modifiers): "\(click(button, count, modifiers)) \(Int(x)),\(Int(y))"
        case .move(let x, let y): "move \(Int(x)),\(Int(y))"
        case .drag(let x, let y, let toX, let toY): "drag \(Int(x)),\(Int(y)) to \(Int(toX)),\(Int(toY))"
        case .scroll(_, _, let direction, let amount): "scroll \(direction.rawValue) \(amount)"
        case .key(let k): "key \(k)"
        case .type(let s): "type \(text(s))"
        case .secret(_, let field): "type the \(field)"
        case .paste(let s): "paste \(text(s))"
        case .chooseFile(let path, _): "choose file \(path)"
        case .wait(let ms): "pause \(ms) ms"
        case .waitFor(let c, _): "wait for \(c.words)"
        case .clickElement(let e, let button, let count, let modifiers, _): "\(click(button, count, modifiers)) \(e.words)"
        case .moveTo(let e, _): "move to \(e.words)"
        }
    }
}

extension JournalEntry {
    /// What became of a request that a rule was about.
    private static let answers = ["once": "allowed once", "run": "allowed until the VM stops", "always": "allowed always", "no": "refused by the person", "deny": "refused by a rule", "nobody": "nobody answered", "ending": "the VM was switched off before an answer", "gone": "the agent was gone before an answer"]

    /// What was asked for, in a few words.
    public var words: String {
        struct Input: Decodable { var actions: [InputAction] }
        let p = params ?? .object([:]), word = action.replacing(/^vm[._]/, with: "").replacing("_", with: " ")
        func text(_ k: String) -> String? { p[k]?.string }
        switch word {
        case "input": if let i: Input = try? p.decode() { return i.actions.map(\.words).joined(separator: "; ") }
        case "element action": if let r: ElementActionRequest = try? p.decode() { return "\(r.action.rawValue) \(r.ref)" + (r.value.map { " \"\($0)\"" } ?? "") }
        case "wait for": if let r: WaitRequest = try? p.decode() { return "wait for " + r.conditions.map(\.words).joined(separator: r.mode == .all ? " and " : " or ") }
        case "exec", "exec start", "exec secret", "exec root": if let r: ExecRequest = try? p.decode() { return ([r.root == true ? "run as root" : "run"] + [r.shell ?? r.command?.joined(separator: " ") ?? r.id].compactMap { $0.map { String($0.prefix(120)) } }).joined(separator: " ") }
        case "copy": if let r: CopyRequest = try? p.decode() { return r.direction == .toVM ? "copy \(r.hostPath) to the VM, \(r.vmPath)" : "copy \(r.vmPath) from the VM to \(r.hostPath)" }
        case "type credential": return "type \(text("field") ?? "?") of the account \(text("account") ?? "?")"
        case "permission": return "\(p["revoke"]?.bool == true ? "take" : "give") the permission \(text("permission") ?? "?") \(p["revoke"]?.bool == true ? "from" : "to") \(text("app") ?? "?")"
        case "clone": return "clone \(text("source") ?? "?") as \(text("name") ?? "?")"
        case "policy": return "\(Self.answers[text("answer") ?? ""] ?? "decided"): \(text("rule") ?? "?") for \(text("for") ?? "?")" + ([text("path") ?? text("account"), text("place").map { "in \($0)" }].compactMap { $0 }.map { ", \($0)" }.joined())
        case "policy.rules": if let r: Policy = try? p.decode() { return "rules for agents: \(r.preset?.rawValue ?? PolicyKind.allCases.filter { r.decision($0) != .allow }.map { "\($0.rawValue) \(r.decision($0).rawValue)" }.joined(separator: ", "))" }
        default: break
        }
        guard case .object(let o) = p, !o.isEmpty else { return word }
        let rest = o.sorted { $0.key < $1.key }.compactMap { k, v -> String? in
            switch v { case .string(let s): "\(k) \(s.prefix(60))"; case .bool(let b): b ? k : nil; case .int(let n): "\(k) \(n)"; case .double(let n): "\(k) \(n)"; default: nil }
        }
        return ([word] + rest).joined(separator: " ")
    }

    /// `18:54:03  mcp-4711  click Button "Save"  0.4 s`
    public func line(_ zone: TimeZone = .current) -> String {
        let when = Date(timeIntervalSince1970: time).formatted(Date.ISO8601FormatStyle(timeZone: zone).time(includingFractionalSeconds: false)), long = seconds >= 0.05 ? "  \((seconds * 10).rounded() / 10) s" : ""
        return "\(when)  \(client)  " + (vm.map { "\($0)  " } ?? "") + words + long + (error.map { "  FAILED \($0.code.rawValue): \($0.message.split(separator: "\n").first ?? "")" } ?? "")
    }
}

extension JournalHead {
    /// `VM test-1  from sequoia  macOS 15.6.1  since 2026-12-25 18:54:03`
    public func line(_ zone: TimeZone = .current) -> String {
        let when = Date(timeIntervalSince1970: began).formatted(Date.ISO8601FormatStyle(dateTimeSeparator: .space, timeZone: zone).year().month().day().time(includingFractionalSeconds: false))
        return [kind == .vm ? "VM \(vm ?? "?")" : "agent \(client ?? "?")", program, image.map { "from \($0)" }, os.map { "macOS \($0)" }, "since \(when)"].compactMap { $0 }.joined(separator: "  ")
    }
}
