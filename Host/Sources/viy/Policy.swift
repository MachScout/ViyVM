import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

extension Decision: ExpressibleByArgument {}
extension Policy.Preset: ExpressibleByArgument {}

struct PolicyCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "policy", abstract: "Show or set what agents may do in a VM.",
        discussion: """
        The rules hold for agents that use viy mcp. They keep an agent from doing something by mistake; they are no wall against a program on this \
        Mac that wants to get around them, for example an agent with a shell, which can run viy itself. What you do yourself has no rules.

        allow: without asking. ask: a window on this Mac asks you each time. deny: not at all. What was never set is allowed, except builds, which are asked. A change holds at once, \
        also while the VM runs.
          viy policy vm                                     show the rules
          viy policy vm --preset careful                    ask before root, files, accounts, permissions, updates and deleting
          viy policy vm --commands ask --files ~/Projects --network deny
          viy policy vm --accounts deny --accounts mail=ask
          viy policy --new-vms --preset careful             for all that are made from now on

        A copy has the rules of what it was made from and those for new VMs, the stricter of both. Allowing more asks for Touch ID or your password.
        """)
    @Argument(help: "A VM or an image.") var vm: String?
    @Flag(help: "The rules for VMs that are made from now on, instead of one VM.") var newVms = false
    @Option(help: "All rules at once: \(Policy.Preset.allCases.map(\.rawValue).joined(separator: ", ")). Other options change it.") var preset: Policy.Preset?
    @Option(help: "Mouse, keyboard and elements.") var input: Decision?
    @Option(help: "Commands as the user of the VM.") var commands: Decision?
    @Option(help: "Commands as root.") var root: Decision?
    @Option(help: "Files of this Mac that are copied or written: a rule, or a folder in which they are allowed. May be repeated; with folders alone the rest is denied.") var files: [String] = []
    @Option(help: "Building Xcode projects on this Mac, which runs their scripts here. Asked without a rule.") var builds: Decision?
    @Option(help: "Typing accounts: a rule, or <account>=<rule>. May be repeated.") var accounts: [String] = []
    @Option(help: "Slowing, blocking and recording the network.") var network: Decision?
    @Option(help: "Permissions of macOS for applications.") var permissions: Decision?
    @Option(help: "Updates, settings and guest tools of the VM.") var system: Decision?
    @Option(help: "Starting, stopping, saving.") var power: Decision?
    @Option(help: "Deleting the VM or its saved state.") var delete: Decision?
    @Option(help: "Making VMs; only with --new-vms.") var make: Decision?
    @Flag(help: "Forget the answers \"always\" and \"until the machine stops\". A new rule forgets those of its kind.") var forgetAnswers = false
    @OptionGroup var common: Common

    func validate() throws {
        if (vm == nil) == !newVms { throw ValidationError(newVms ? "Name a VM or give --new-vms, not both." : "Name a VM, or give --new-vms.") }
        if make != nil, !newVms { throw ValidationError("--make is only for --new-vms: it is not about one VM.") }
    }

    private var single: [(PolicyKind, Decision?)] { [(.input, input), (.commands, commands), (.root, root), (.builds, builds), (.network, network), (.permissions, permissions), (.system, system), (.power, power), (.delete, delete), (.make, make)] }
    var changes: Bool { preset != nil || !files.isEmpty || !accounts.isEmpty || forgetAnswers || single.contains { $0.1 != nil } }

    /// What is given replaces the whole rule of its kind; everything else stays.
    func apply(to p: inout Policy) throws {
        if let preset {
            let make = p[.make]
            p = Policy(preset)
            if !newVms { p[.make] = .allow } else if preset != .looking { p[.make] = make }
        }
        for (k, d) in single { if let d { p.set(k, d) } }
        if !files.isEmpty {
            let rules = files.compactMap(Decision.init(rawValue:))
            guard rules.count < 2 else { throw ViyError(.badRequest, "--files has two rules.", hint: "Give one of allow, ask, deny, and any number of folders.") }
            p.folders = try files.filter { Decision(rawValue: $0) == nil }.map(Home.ruleFolder).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
            p.set(.files, rules.first ?? .deny)
        }
        if !accounts.isEmpty {
            p.accounts = [:]
            var rest: [Decision] = []
            for text in accounts {
                // The name may have an = in it, the rule can't.
                let cut = text.lastIndex(of: "="), word = cut.map { String(text[text.index(after: $0)...]) } ?? text
                guard let d = Decision(rawValue: word), cut != text.startIndex else { throw ViyError(.badRequest, "\"\(text)\" is no rule for accounts.", hint: "Like: --accounts deny --accounts mail=ask") }
                if let cut { p.accounts[String(text[..<cut])] = d } else { rest.append(d) }
            }
            guard rest.count < 2 else { throw ViyError(.badRequest, "--accounts has two rules for all accounts.", hint: "Like: --accounts deny --accounts mail=ask") }
            p.set(.accounts, rest.first ?? p[.accounts])
        }
        if forgetAnswers { p.forget() }
    }

    struct Shown: Encodable {
        var vm: String?, preset: String?, rules: [String: Decision], folders: [String], accounts: [String: Decision], always: [ViyCore.Grant], untilStop: [ViyCore.Grant]
        init(_ vm: String?, _ p: Policy) {
            self.vm = vm; preset = p.preset?.rawValue; folders = p.folders; accounts = p.accounts; always = p.always.sorted(); untilStop = p.untilStop.sorted()
            rules = Dictionary(uniqueKeysWithValues: PolicyKind.allCases.filter { vm == nil || $0 != .make }.map { ($0.rawValue, p.decision($0)) })
        }
    }

    func run() throws {
        let home = common.home
        var p: Policy
        if changes {
            // Rules that can't be read allow nothing but looking, so that is what the new ones are compared with.
            let old: Policy, broken: Bool
            do { old = try home.policy(vm); broken = false } catch let e as ViyError where e.code == .notAllowed && preset != nil { old = Policy(.looking); broken = true }
            p = old
            try apply(to: &p)
            if p.isLooser(than: old) { try Approval.loosen(vm) }
            p = try home.changePolicy(vm, anew: broken, apply)
        } else { p = try home.policy(vm) }
        if common.json { return Output.json(Shown(vm, p)) }
        print("Agents\(vm.map { " in \($0)" } ?? " in new VMs"): \(p.preset?.rawValue ?? "rules of its own")")
        p.lines(newVMs: vm == nil).forEach { print("  \($0)") }
        if changes, vm != nil, let new = try? home.policy(nil), new[.make] != .deny, new.isLooser(than: p) {
            print("An agent may still make another VM, where only the rules for new VMs hold. See: viy policy --new-vms")
        }
    }
}
