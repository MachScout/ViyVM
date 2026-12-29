import SwiftUI
import ViyCore
import ViyProtocol

/// What agents may do in a machine, or in new ones when it has no name. Each change holds at once, also while the machine runs.
struct RulesForm: View {
    var name: String?
    @State private var policy: Policy?
    @State private var problem: String?
    @State private var accounts: [String]

    /// `policy` and `accounts` are made up in tests.
    init(name: String?, policy: Policy? = nil, accounts: [String] = []) { self.name = name; _policy = State(initialValue: policy); _accounts = State(initialValue: accounts); isReal = policy == nil }
    private let isReal: Bool

    var body: some View {
        Form {
            if let p = policy {
                Section {
                    Picker(tr("Agents may"), selection: Binding(get: { p.preset }, set: { if let new = $0 { choose(new) } })) {
                        ForEach(Policy.Preset.allCases, id: \.self) { Text($0.words).tag($0 as Policy.Preset?) }
                        if p.preset == nil { Divider(); Text(tr("Chosen One by One")).tag(nil as Policy.Preset?) }
                    }
                } footer: { note }
                Section {
                    ForEach(PolicyKind.allCases.filter { name == nil || $0 != .make }, id: \.self) { k in
                        row(k, p)
                        if k == .files, p[.files] != .allow || !p.folders.isEmpty { folders(p) }
                        if k == .accounts { named(p) }
                    }
                } footer: { Text(tr("Looking at the machine is always allowed.")).foregroundStyle(.secondary) }
                if !p.always.isEmpty || !p.untilStop.isEmpty { answers(p) }
            } else if problem == nil { ProgressView() }
            if let problem {
                Section {
                    Text(problem).foregroundStyle(.red)
                    if policy == nil { HStack { Spacer(); Button(tr("Set the Rules Anew…")) { change(anew: true) { $0 = Policy(.looking) } } } }
                } footer: { if policy == nil { Text(tr("The new rules begin with “Only Looking”.")).foregroundStyle(.secondary) } }
            }
        }
        .formStyle(.grouped)
        .task { if isReal { await read() } }
    }

    private var note: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("The rules hold for agents that use the tools of ViyVM. They keep an agent from doing something by mistake. They don't stop a program that runs on this Mac under your name and wants to get around them."))
            if name == nil { Text(tr("A copy also takes the rules of what it is made from; the stricter ones hold.")) }
            else { Text(tr("An agent that may create other machines is held there only by the rules for new machines.")) }
        }.foregroundStyle(.secondary)
    }

    private func row(_ k: PolicyKind, _ p: Policy) -> some View {
        Picker(selection: Binding(get: { p.decision(k) }, set: { d in change { $0.set(k, d) } })) {
            ForEach(Decision.allCases, id: \.self) { Text($0.words).tag($0).disabled(k == .root && $0 < p[.commands]) }
        } label: { Text(k == .files && !p.folders.isEmpty ? tr("Files elsewhere on this Mac") : k == .accounts && !p.accounts.isEmpty ? tr("Other accounts") : k.title); Text(k.note) }
    }

    @ViewBuilder private func folders(_ p: Policy) -> some View {
        ForEach(p.folders, id: \.self) { f in
            HStack {
                Text(tr("Allowed in %1", (f as NSString).abbreviatingWithTildeInPath)).lineLimit(1).truncationMode(.middle)
                Spacer()
                remove(tr("Take %1 off the list", f)) { $0.folders.removeAll { $0 == f } }
            }
        }
        HStack { Spacer(); Button(tr("Allow a Folder…")) { Task { await addFolder() } } }
    }

    @ViewBuilder private func named(_ p: Policy) -> some View {
        ForEach(p.accounts.sorted { $0.key < $1.key }, id: \.key) { name, d in
            HStack {
                Picker(name, selection: Binding(get: { d }, set: { d in change { $0.accounts[name] = d; $0.forget { $0 == Grant(.accounts, name) } } })) { ForEach(Decision.allCases, id: \.self) { Text($0.words).tag($0) } }
                remove(tr("Take %1 off the list", name)) { $0.accounts[name] = nil }
            }
        }
        let rest = accounts.filter { p.accounts[$0] == nil }
        if !rest.isEmpty {
            HStack { Spacer(); Menu(tr("Rule for One Account")) { ForEach(rest, id: \.self) { a in Button(a) { change { $0.accounts[a] = .ask } } } }.fixedSize() }
        }
    }

    private func answers(_ p: Policy) -> some View {
        Section {
            ForEach(p.always.sorted(), id: \.self) { answer($0, tr("Always")) }
            ForEach(p.untilStop.sorted(), id: \.self) { answer($0, tr("Until the Machine Stops")) }
        } header: { Text(tr("Allowed by Your Answers")) }
    }
    private func answer(_ g: Grant, _ howLong: String) -> some View {
        HStack {
            VStack(alignment: .leading) { Text(g.kind.title); if let w = g.words { Text(w).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle) } }
            Spacer()
            Text(howLong).foregroundStyle(.secondary)
            remove(tr("Ask again")) { $0.forget { $0 == g } }
        }
    }

    private func remove(_ title: String, _ f: @escaping (inout Policy) -> Void) -> some View {
        Button { change(f) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help(title).accessibilityLabel(title)
    }

    // MARK: Actions

    /// Folders, accounts and answers were chosen one by one, so another preset leaves none of them behind.
    private func choose(_ new: Policy.Preset) { change { let make = $0[.make]; $0 = Policy(new); if name != nil { $0[.make] = .allow } else if new != .looking { $0[.make] = make == .deny ? .allow : make } } }

    private func addFolder() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = tr("A folder of this Mac whose files agents may read and write"); panel.prompt = tr("Allow")
        guard await panel.begin() == .OK, let url = panel.url else { return }
        do { let f = try Home.ruleFolder(url.path); change { if !$0.folders.contains(f) { $0.folders.append(f) } } } catch { problem = Self.text(error) }
    }

    private func read() async {
        let home = Home.current(), name = name
        do { policy = try await blocking { try home.policy(name) }; problem = nil } catch { policy = nil; problem = Self.text(error) }
        accounts = (try? await blocking { try Credentials.store().list().map(\.account) }) ?? []
    }

    /// Changes only what was clicked: an answer to a question may have come into the file meanwhile.
    private func change(anew: Bool = false, _ f: (inout Policy) -> Void) {
        guard isReal else { return }
        do { policy = try Home.current().changePolicy(name, anew: anew, f); problem = nil } catch { problem = Self.text(error) }
    }
    private static func text(_ error: any Error) -> String { (error as? ViyError)?.message ?? error.localizedDescription }
}

struct RulesSheet: View {
    var name: String
    var policy: Policy?
    var accounts: [String] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        RulesForm(name: name, policy: policy, accounts: accounts)
            .safeAreaInset(edge: .top) { Text(tr("Rules for agents in “%1”", name)).font(.headline).frame(maxWidth: .infinity).padding(.top, 12) }
            .safeAreaInset(edge: .bottom) { HStack { Spacer(); Button(tr("Done")) { dismiss() }.keyboardShortcut(.defaultAction) }.padding().background(.bar) }
            .frame(width: 540, height: 680)
    }
}
