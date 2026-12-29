import Foundation
import ViyProtocol

/// Acts on an element by its reference and reads it again to tell what happened.
public struct ElementActor<Node: AXNode> {
    let refs: RefTable<Node>
    /// How long to look for a change.
    var patience = 0.5
    var pause: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }
    var now: () -> Double = { ProcessInfo.processInfo.systemUptime }
    public init(refs: RefTable<Node>) { self.refs = refs }

    /// The element behind the reference, if it is still the same.
    public func check(_ ref: String) throws -> (node: Node, facts: AXFacts, info: ElementInfo) {
        let (node, identity) = try refs.find(ref)
        do {
            let (facts, info) = try node.describe()
            guard RefTable<Node>.Identity(facts, info) == identity else { throw RefTable<Node>.stale(ref) }
            return (node, facts, info)
        } catch AXFailure.timeout { throw Self.silent } catch AXFailure.gone { refs.remove(ref); throw RefTable<Node>.stale(ref) }
        catch let e as AXFailure { throw ViyError(.internalError, "Accessibility failed: \(e)") }
    }

    static var silent: ViyError { ViyError(.timeout, "The application does not answer.", hint: "Look at a screenshot; it may be busy or hung.") }

    public func act(_ r: ElementActionRequest) throws -> ElementActionResult {
        let (node, facts, before) = try check(r.ref)
        func unsupported(_ why: String, _ hint: String? = nil) -> ViyError { ViyError(.actionUnsupported, "\(before.role) \"\(before.name ?? "")\" \(why)", hint: hint) }
        if !facts.enabled, r.action != .scrollToVisible { throw unsupported("is disabled.") }

        // An action may open a dialog and answer only when it closes: then it was sent all the same.
        var answered = true
        do {
            switch r.action {
            case .setValue:
                guard let value = r.value, value != .null else { throw ViyError(.badRequest, "set_value needs a value.") }
                guard try node.canSetValue() else { throw AXFailure.unsupported }
                // Safari takes a value only for the field that has the focus, and does not say so. Whether a password
                // field took it can't be seen, so that one gets the focus first.
                if facts.isSecure { try? node.focus() }
                try node.set(value: value)
                if !facts.isSecure, !facts.focused, case .string = value, before.actions.contains(ElementAction.focus.rawValue), before.value != value,
                   try !settles(node, before) {
                    try node.focus(); try node.set(value: value)
                }
            case .focus: try node.focus()
            case .scrollToVisible:
                let name = try node.actionNames().first(where: r.action.names.contains)
                let outcome: Revealer<Node>.Outcome
                do { outcome = try Revealer(refs: refs, pause: pause, now: now).reveal(node, offered: name) } catch is Revealer<Node>.Reused { throw RefTable<Node>.stale(r.ref) }
                switch outcome {
                case .visible: break
                case .noArea: if name == nil { throw AXFailure.unsupported }
                case .late: if name == nil { throw ViyError(.timeout, "\(before.role) \"\(before.name ?? "")\" is not in view yet after \(Int(Revealer<Node>.patience)) s of scrolling.", hint: "Ask again to go on from here.") }
                case .hidden: if name == nil { throw unsupported("could not be brought into view.", "Scroll with the mouse wheel instead.") }
                }
            case .press, .showMenu:
                let has = try node.actionNames()
                guard let name = r.action.names.first(where: has.contains) else { throw AXFailure.unsupported }
                try node.perform(name)
            }
        } catch AXFailure.timeout { answered = false } catch AXFailure.gone { refs.remove(r.ref); return .init(outcome: .gone) }
        catch let e as AXFailure {
            let hint = r.action == .scrollToVisible ? "Scroll with the mouse wheel instead." : "Use mouse and keyboard input instead."
            throw unsupported(e == .unsupported ? "does not support \(r.action.rawValue)." : "refused \(r.action.rawValue): \(e).", hint)
        }

        var after = before, waited = 0.0
        while true {
            do {
                let (f, now) = try node.describe()
                // A list may have put another row into it on the way.
                if r.action == .scrollToVisible, RefTable<Node>.Identity(f, now) != RefTable<Node>.Identity(facts, before) { throw RefTable<Node>.stale(r.ref) }
                after = now
                // Setting a value may move the focus too; only the value counts then.
                if r.action == .setValue ? now.value != before.value : now != before {
                    refs.update(r.ref, f, now)
                    return .init(outcome: .changed, element: named(now, r.ref))
                }
            } catch AXFailure.gone { refs.remove(r.ref); return .init(outcome: .gone) } catch let e as ViyError { throw e } catch { answered = false }
            if waited >= patience { break }
            pause(0.05); waited += 0.05
        }
        // What was put into a password field is never read back.
        let blind = facts.isSecure && r.action == .setValue
        return .init(outcome: answered && !blind ? .unchanged : .unknown, element: named(after, r.ref))
    }

    /// Whether the value becomes another one within a short time.
    private func settles(_ node: Node, _ before: ElementInfo) throws -> Bool {
        for _ in 0..<6 {
            if try node.describe().info.value != before.value { return true }
            pause(0.05)
        }
        return false
    }

    private func named(_ i: ElementInfo, _ ref: String) -> ElementInfo { var i = i; i.ref = ref; return i }
}
