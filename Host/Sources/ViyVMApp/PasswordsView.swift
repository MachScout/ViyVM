import SwiftUI
import ViyCore

struct PasswordsView: View {
    @Bindable var accounts: Accounts
    @State private var selection: String?
    @State private var editing: Editing?
    @State private var deleting: String?
    @Environment(\.controlActiveState) private var active

    struct Editing: Identifiable { var account: CredentialSummary?; var id: String { account?.account ?? "" } }

    init(accounts: Accounts, selection: String? = nil) { self.accounts = accounts; _selection = State(initialValue: selection) }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                if !accounts.others.isEmpty { Section(tr("Accounts")) { ForEach(accounts.others, id: \.account) { Text($0.account).tag($0.account) } } }
                if !accounts.machines.isEmpty { Section(tr("Users of machines")) { ForEach(accounts.machines, id: \.account) { Text($0.account).tag($0.account) } } }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 4) {
                    Button { editing = Editing() } label: { Image(systemName: "plus").frame(width: 18, height: 18) }.help(tr("Add an account")).accessibilityLabel(tr("Add an account")).disabled(accounts.unavailable != nil)
                    Button { deleting = selection } label: { Image(systemName: "minus").frame(width: 18, height: 18) }.help(tr("Delete the account")).accessibilityLabel(tr("Delete the account")).disabled(chosen == nil)
                    Spacer()
                }
                .buttonStyle(.borderless).padding(8)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
        } detail: { detail }
        .frame(minWidth: 620, minHeight: 340)
        .navigationTitle(tr("Passwords"))
        .task { await accounts.refresh() }
        .onChange(of: selection) { accounts.forget() }
        // The terminal and builds change accounts too.
        .onChange(of: active) { _, now in if now == .key { Task { await accounts.refresh() } } else { accounts.forget() } }
        .onDisappear { accounts.forget() }
        .sheet(item: $editing) { e in AccountSheet(accounts: accounts, account: e.account) { selection = $0 } }
        .alert(tr("Delete the account “%1”?", deleting ?? ""), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { a in
            Button(tr("Delete"), role: .destructive) { Task { await accounts.remove(a) } }
            Button(tr("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { a in
            let users = accounts.list.first { $0.account == a }?.usedBy
            Text((users.map { tr("It is still used by: %1", AccountUse.words($0)) + "\n\n" } ?? "") + (Accounts.isMachine(a) ? tr("Machines with this user will no longer be able to type their password, also at login. This can't be undone.") : tr("Its passwords will be deleted from the Keychain. This can't be undone.")))
        }
        .alert(accounts.problem?.title ?? "", isPresented: Binding(get: { accounts.problem != nil && editing == nil }, set: { if !$0 { accounts.problem = nil } }), presenting: accounts.problem) { _ in Button(tr("OK")) {} } message: { Text($0.text) }
    }

    private var chosen: CredentialSummary? { accounts.list.first { $0.account == selection } }

    @ViewBuilder private var detail: some View {
        if let why = accounts.unavailable {
            ContentUnavailableView(tr("The accounts are not available"), systemImage: "lock.slash", description: Text(why))
        } else if let a = chosen {
            AccountView(accounts: accounts, account: a) { editing = Editing(account: a) }
        } else if accounts.loaded, accounts.list.isEmpty {
            ContentUnavailableView {
                Label(tr("No accounts yet"), systemImage: "key")
            } description: { Text(tr("ViyVM types them into machines itself; the agent only names the account.")) } actions: { Button(tr("Add an Account…")) { editing = Editing() } }
        } else if accounts.loaded { Text(tr("Choose an account")).foregroundStyle(.secondary) } else { ProgressView() }
    }
}

/// The fields of an account; values only after the person has confirmed.
struct AccountView: View {
    var accounts: Accounts
    var account: CredentialSummary
    var edit: () -> Void

    var body: some View {
        Form {
            Section {
                ForEach(account.fields.sorted(by: Fields.before), id: \.self) { f in
                    LabeledContent(Fields.title(f, looking: true)) {
                        HStack {
                            let open = accounts.open.contains(f)
                            // Drawn again every second, because one-time codes change.
                            if open, f == Credential.totp { TimelineView(.periodic(from: .now, by: 1)) { t in value(f, t.date) } } else { value(f, Date()) }
                            Button { open ? accounts.hide(f) : ask { await accounts.show(f, of: account.account) } } label: { Image(systemName: open ? "eye.slash" : "eye") }
                                .help(open ? tr("Hide") : tr("Show")).accessibilityLabel(open ? tr("Hide") : tr("Show"))
                            Button { ask { await accounts.copy(f, of: account.account) } } label: { Image(systemName: "doc.on.doc") }
                                .help(tr("Copy")).accessibilityLabel(tr("Copy"))
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } header: {
                HStack { Text(account.account).font(.title3).textSelection(.enabled); Spacer(); Button(tr("Edit…"), action: edit) }
            } footer: { Text(tr("Showing and copying asks for Touch ID or the password of this Mac. After a minute the values are hidden again, and the clipboard is cleared.")).foregroundStyle(.secondary) }
            Section {
                LabeledContent(tr("Applications and sites"), value: account.places.isEmpty ? tr("All") : account.places.joined(separator: ", "))
                LabeledContent(tr("Confirming each time"), value: account.confirm == true ? tr("On") : tr("Off"))
                if let users = account.usedBy { LabeledContent(tr("Used by"), value: AccountUse.words(users)) }
            }
            Section {
                LabeledContent(tr("Visible fields"), value: account.allowVisible == true ? tr("Allowed") : account.visibleFields.map { tr("Only for: %1", $0.joined(separator: ", ")) } ?? tr("Not allowed"))
            } footer: { Text(tr("Whether passwords of this account may be typed where they can be seen on the screen of the machine, for example in a terminal.")).foregroundStyle(.secondary) }
            Section {
                LabeledContent(tr("Machines without guest tools"), value: account.allowUnchecked == true ? tr("Allowed") : tr("Not allowed"))
            } footer: { Text(tr("Whether agents may have passwords of this account typed where ViyVM can't see which field is active.")).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped).disabled(accounts.busy)
    }

    private func ask(_ job: @escaping @MainActor () async -> Void) { Task { await job() } }

    @ViewBuilder private func value(_ f: String, _ now: Date) -> some View {
        if let v = accounts.value(f, of: account.account, at: now) {
            HStack {
                Text(v).monospaced().textSelection(.enabled)
                if f == Credential.totp, let end = accounts.codeEnds(now) { Text(tr("%1 s left", Int(end.timeIntervalSince(now).rounded(.up)))).foregroundStyle(.secondary).monospacedDigit() }
            }
        } else { Text(verbatim: "••••••••").foregroundStyle(.secondary).accessibilityLabel(tr("Hidden")) }
    }
}

enum Fields {
    static let usual = ["login", "email", "password", Credential.totp]
    /// The usual ones first, in their usual order.
    static func before(_ a: String, _ b: String) -> Bool { (usual.firstIndex(of: a) ?? 99, a) < (usual.firstIndex(of: b) ?? 99, b) }
    static func title(_ f: String, looking: Bool) -> String {
        switch f {
        case "login": tr("User name")
        case "email": tr("Email")
        case "password": tr("Password")
        case Credential.totp: looking ? tr("One-time code") : tr("Setup key of one-time codes")
        default: f
        }
    }
}

/// What the person typed, and the change that comes out of it.
struct AccountDraft: Equatable {
    struct Field: Identifiable, Equatable { var name: String; var old: Bool; var text = ""; var id: String { name } }
    var name = ""
    var fields: [Field]
    var allowVisible = false, allowUnchecked = false, confirm = false
    /// Lists as the person writes them, with commas.
    var visibleFields = "", apps = "", sites = ""
    let account: CredentialSummary?

    init(_ a: CredentialSummary?) {
        account = a
        name = a?.account ?? ""; allowVisible = a?.allowVisible ?? false; allowUnchecked = a?.allowUnchecked ?? false; confirm = a?.confirm ?? false
        visibleFields = Self.text(a?.visibleFields); apps = Self.text(a?.apps); sites = Self.text(a?.sites)
        fields = a.map { $0.fields.sorted(by: Fields.before).map { Field(name: $0, old: true) } } ?? [Field(name: "login", old: false), Field(name: "password", old: false)]
    }

    static func text(_ l: [String]?) -> String { (l ?? []).joined(separator: ", ") }
    static func list(_ t: String) -> [String] { t.split { $0 == "," || $0.isWhitespace }.map(String.init) }

    var changed: Bool { self != AccountDraft(account) }

    /// Why it can't be saved, or nil. Empty when nothing is wrong but nothing is ready either.
    func problem(taken: [String]) -> String? {
        if name.isEmpty { return "" }
        do { try Credential.check(account: name) } catch { return tr("Up to 100 characters, without line breaks and slashes.") }
        if name != account?.account, taken.contains(name) { return tr("This name is taken.") }
        if let key = fields.first(where: { $0.name == Credential.totp })?.text, !key.isEmpty, (try? TOTP(Secret(key))) == nil { return tr("The setup key is not right: use the otpauth:// address, or the letters and digits shown next to the QR code.") }
        do { try Self.list(visibleFields).forEach(Credential.check(field:)) } catch { return tr("Names of fields have Latin letters, digits, dashes and underscores.") }
        for a in Self.list(apps) where (try? AccountBinding.app(a)) == nil { return tr("“%1” is not the bundle identifier of an application. For example: com.apple.Terminal", a) }
        for a in Self.list(sites) where (try? AccountBinding.site(a)) == nil { return tr("“%1” is not a web site. For example: login.example.com or *.example.com", a) }
        return fields.contains { $0.old || !$0.text.isEmpty } ? nil : ""
    }

    var edit: CredentialEdit {
        var e = CredentialEdit()
        e.new = account == nil
        for f in fields where !f.text.isEmpty { e.set[f.name] = Secret(f.text) }
        e.remove = (account?.fields ?? []).filter { f in !fields.contains { $0.name == f } }
        if let account, account.account != name { e.rename = name }
        if allowVisible != (account?.allowVisible ?? false) { e.allowVisible = allowVisible }
        if allowUnchecked != (account?.allowUnchecked ?? false) { e.allowUnchecked = allowUnchecked }
        if confirm != (account?.confirm ?? false) { e.confirm = confirm }
        if visibleFields != Self.text(account?.visibleFields) { e.visibleFields = Self.list(visibleFields) }
        if apps != Self.text(account?.apps) { e.apps = Self.list(apps) }
        if sites != Self.text(account?.sites) { e.sites = Self.list(sites) }
        return e
    }
}

struct AccountSheet: View {
    @Bindable var accounts: Accounts
    var account: CredentialSummary?
    var done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AccountDraft
    @State private var asking = false
    @State private var naming = false
    @State private var other = ""

    init(accounts: Accounts, account: CredentialSummary?, done: @escaping (String) -> Void) { self.accounts = accounts; self.account = account; self.done = done; _draft = State(initialValue: AccountDraft(account)) }

    private var problem: String? { draft.problem(taken: accounts.list.map(\.account)) }

    var body: some View {
        Form {
            Section {
                TextField(tr("Name"), text: $draft.name)
                if let problem, !problem.isEmpty { Text(problem).font(.callout).foregroundStyle(.red) }
                if let account, Accounts.isMachine(account.account), draft.name != account.account { Text(tr("Machines find this user by the name of the account. After renaming they will not find it.")).font(.callout).foregroundStyle(.orange) }
            } header: { Text(account == nil ? tr("New account") : tr("Account “%1”", account!.account)) }
            Section {
                ForEach($draft.fields) { $f in
                    HStack {
                        SecretField(title: Fields.title(f.name, looking: false), text: $f.text, prompt: f.old ? tr("Unchanged") : "", secret: !Credential.isVisible(f.name))
                        Button { draft.fields.removeAll { $0.name == f.name } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help(tr("Remove the field")).accessibilityLabel(tr("Remove the field %1", f.name))
                    }
                }
                Menu(tr("Add a Field")) {
                    ForEach(Fields.usual.filter { u in !draft.fields.contains { $0.name == u } }, id: \.self) { u in Button(Fields.title(u, looking: false)) { add(u) } }
                    Button(tr("Other…")) { other = ""; naming = true }
                }
                .fixedSize()
            }
            Section {
                TextField(tr("Applications"), text: $draft.apps, prompt: Text(verbatim: "com.example.App"))
                TextField(tr("Web sites, in Safari"), text: $draft.sites, prompt: Text(verbatim: "login.example.com, *.example.org"))
                Toggle(isOn: $draft.confirm) {
                    Text(tr("Confirm each time"))
                    Text(tr("Touch ID or the password of this Mac, whoever wants the account typed."))
                }
            } footer: { Text(tr("The account will be typed only in these applications and sites. If none are named, it may go anywhere.")).foregroundStyle(.secondary) }
            Section {
                TextField(tr("Fields that may be visible"), text: $draft.visibleFields, prompt: Text(verbatim: "code"))
                Toggle(isOn: $draft.allowVisible) {
                    Text(tr("Allow in visible fields"))
                    Text(tr("The password may then be typed where it can be seen on the screen of the machine, so the agent can see it too."))
                }
                Toggle(isOn: $draft.allowUnchecked) {
                    Text(tr("Allow in machines without guest tools"))
                    Text(tr("ViyVM can't see there which field is active. A password in a wrong field is visible on the screen, for the agent too."))
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button(tr("Cancel"), role: .cancel) { if draft.changed { asking = true } else { dismiss() } }.keyboardShortcut(.cancelAction)
                Button(tr("Save")) { save() }.keyboardShortcut(.defaultAction).disabled(problem != nil || !draft.changed || accounts.busy)
            }.padding()
        }
        .frame(width: 480).fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(draft.changed)
        .alert(tr("Discard the changes?"), isPresented: $asking) {
            Button(tr("Discard"), role: .destructive) { dismiss() }
            Button(tr("Go On Editing"), role: .cancel) {}.keyboardShortcut(.defaultAction)
        }
        .alert(tr("Name of the field"), isPresented: $naming) {
            TextField(tr("For example pin"), text: $other)
            Button(tr("Add")) { add(other) }.disabled((try? Credential.check(field: other)) == nil)
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text(tr("Latin letters, digits, dashes and underscores.")) }
        .alert(accounts.problem?.title ?? "", isPresented: Binding(get: { accounts.problem != nil }, set: { if !$0 { accounts.problem = nil } }), presenting: accounts.problem) { _ in Button(tr("OK")) {} } message: { Text($0.text) }
    }

    private func add(_ name: String) {
        guard (try? Credential.check(field: name)) != nil, !draft.fields.contains(where: { $0.name == name }) else { return }
        draft.fields.append(.init(name: name, old: account?.fields.contains(name) == true))
    }

    private func save() {
        Task { if let now = await accounts.save(account?.account ?? draft.name, draft.edit) { done(now.account); dismiss() } }
    }
}

/// While the cursor is in a secret field, macOS keeps other programs from reading the keyboard. The eye shows what is typed, in a usual field without that protection.
struct SecretField: View {
    var title: String
    @Binding var text: String
    var prompt: String
    var secret: Bool
    @State private var open = false

    var body: some View {
        if secret, !open { SecureField(title, text: $text, prompt: Text(prompt)) } else { TextField(title, text: $text, prompt: Text(prompt)) }
        if secret { Button { open.toggle() } label: { Image(systemName: open ? "eye.slash" : "eye") }.buttonStyle(.borderless).help(open ? tr("Hide") : tr("Show")).accessibilityLabel(open ? tr("Hide") : tr("Show")) }
    }
}
