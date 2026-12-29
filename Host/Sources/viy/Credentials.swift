import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

struct CredentialsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "credentials", abstract: "Accounts that can be typed into a VM. They are kept in the Keychain.",
        discussion: "Any field name works. login and email count as visible, all others as secret. The user of a VM is the account macos:<image>.",
        subcommands: [List.self, Show.self, Set.self, Edit.self, Import.self, Remove.self])

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the accounts, their fields and who uses them, without values.")
        @OptionGroup var common: Common
        func run() throws {
            var all = try Credentials.store().list()
            if let use = CredentialsCommand.use(common.home, Swift.Set(all.map(\.account))) { for i in all.indices { all[i].usedBy = use.users[all[i].account] } }
            if common.json { return Output.json(all) }
            if all.isEmpty { print("No accounts. Add one with: viy credentials set <account>") }
            for a in all {
                print("\(a.account): \(a.fields.joined(separator: ", "))" + (a.notes.isEmpty ? "" : " (\(a.notes.joined(separator: "; ")))"))
                if let u = a.usedBy { print("    used by: \(AccountUse.words(u))") }
            }
        }
    }

    /// Nil when the folder with the VMs can't be looked into now. The accounts do without it, so nobody waits for a question of macOS.
    static func use(_ home: Home, _ known: Swift.Set<String>) -> AccountUse? { (try? home.checkAccess { throw $0 }) == nil ? nil : AccountUse(home, known: known) }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the values of an account to the person at this Mac.",
            discussion: "macOS asks for Touch ID or the password of the Mac every time. For totp the code of this moment is shown, not the key.")
        @Argument var account: String
        @Option(help: "Only this field.") var field: String?
        @OptionGroup var common: Common
        func run() throws {
            // A wrong name is told before anybody is asked.
            let c = try Credentials.store().find(account)
            if let field { _ = try c.text(field, account: account) }
            try Approval.ask(account)
            let shown = try ShownCredential(c, only: field, account: account)
            if common.json { return Output.json(shown) }
            for (k, v) in shown.fields.sorted(by: { $0.key < $1.key }) { print(field == nil ? "\(k): \(v)" : v) }
            if let now = shown.codes.first { print(field == nil ? "totp: \(now.code)" : now.code) }
        }
    }

    struct Edit: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change an account as JSON from standard input says, all or nothing.",
            discussion: #"""
            {"set": {"password": "…"}, "remove": ["pin"], "rename": "work", "allowVisible": false, "allowUnchecked": false}, and "new": true for an account that must not exist yet.
            Lists take the place of the old ones: "apps": ["com.apple.Terminal"], "sites": ["login.example.com"], "visibleFields": ["code"]. "confirm": true asks you each time.
            When the account may go to more places than before, macOS asks for Touch ID or the password of the Mac.
            """#)
        @Argument var account: String
        @OptionGroup var common: Common
        func run() throws {
            guard isatty(STDIN_FILENO) == 0 else { throw ViyError(.badRequest, "The change comes from standard input.", hint: "In a terminal use: viy credentials set \(account)") }
            let now = try CredentialEdit(json: FileHandle.standardInput.readDataToEndOfFile()).apply(to: Credentials.store(), account) { try Approval.loosen(account: account) }
            common.json ? Output.json(now) : common.done("Saved \(now.account): \(now.fields.joined(separator: ", "))")
        }
    }

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add or change an account. Asks for the values; secrets are not shown.",
            discussion: """
            An empty answer leaves the field as it is. Where the account may go, for example:
              viy credentials set shop --site login.example.com --site '*.example.org'
              viy credentials set shop --app com.example.Shop
              viy credentials set shop --visible-field code      a code that sites ask for in an ordinary field
              viy credentials set bank --confirm                 Touch ID each time, whoever wants to type it
            --app, --site and --visible-field take the place of the old list of their kind. When the account may go to more places than \
            before, macOS asks for Touch ID or the password of the Mac.
            """)
        @Argument var account: String
        @Option(name: .customLong("field"), help: "Ask for this field; may be repeated. Default: login, email, password.") var fields: [String] = []
        @Flag(inversion: .prefixedNo, help: "Let secrets of this account go into fields that are not password fields, such as a terminal.") var allowVisible: Bool?
        @Flag(inversion: .prefixedNo, help: "Let secrets of this account go into VMs without guest tools, where ViyVM can't see which field has the focus.") var allowUnchecked: Bool?
        @Option(name: .customLong("visible-field"), help: "Let this field alone go into fields that are not password fields; may be repeated.") var visibleFields: [String] = []
        @Flag(help: "Take the list of --visible-field away.") var noVisibleFields = false
        @Option(name: .customLong("app"), help: "Bundle identifier of an application that this account is for; may be repeated.") var apps: [String] = []
        @Option(name: .customLong("site"), help: "Web site that this account is for, in Safari; may be repeated.") var sites: [String] = []
        @Flag(help: "Let the account go into every application and site again.") var anywhere = false
        @Flag(inversion: .prefixedNo, help: "Ask for Touch ID or the password of this Mac each time that the account is typed.") var confirm: Bool?
        @OptionGroup var common: Common

        func validate() throws {
            if anywhere, !apps.isEmpty || !sites.isEmpty { throw ValidationError("Use either --anywhere, or --app and --site.") }
            if noVisibleFields, !visibleFields.isEmpty { throw ValidationError("Use either --visible-field or --no-visible-fields.") }
        }
        private var changesOnlyRules: Bool { (allowVisible ?? allowUnchecked ?? confirm) != nil || anywhere || noVisibleFields || !visibleFields.isEmpty || !apps.isEmpty || !sites.isEmpty }

        func run() throws {
            let store = Credentials.store()
            let old = try store.read(account)
            // Only changing where it may go asks for no values.
            let ask = fields.isEmpty ? (changesOnlyRules && old != nil ? [] : ["login", "email", "password"]) : fields
            guard ask.isEmpty || isatty(STDIN_FILENO) == 1 else { throw ViyError(.badRequest, "Values are typed in a terminal.", hint: "From a script use: viy credentials import -") }
            let new = try changed(old ?? Credential(), ask) { field in
                if Credential.isVisible(field) { print("\(field): ", terminator: ""); fflush(stdout); return readLine() ?? "" }
                return try Self.hidden("\(field): ")
            }
            guard !new.fields.isEmpty else { throw ViyError(.badRequest, "Nothing was entered; the account was not saved.") }
            if let old, new.isLooser(than: old) { try Approval.loosen(account: account) }
            try store.write(account, new)
            common.done("Saved \(account): \(new.fields.keys.sorted().joined(separator: ", "))")
        }

        func changed(_ old: Credential, _ ask: [String], _ prompt: (String) throws -> String) throws -> Credential {
            try Credential.check(account: account)
            try ask.forEach(Credential.check(field:))
            var c = old
            for f in ask {
                let v = Secret(try prompt(f))
                if v.isEmpty { continue }
                if f == Credential.totp { _ = try TOTP(v) }
                c.fields[f] = v
            }
            if let allowVisible { c.allowVisible = allowVisible }
            if let allowUnchecked { c.allowUnchecked = allowUnchecked }
            if let confirm { c.confirm = confirm }
            if noVisibleFields { c.visibleFields = [] }
            if !visibleFields.isEmpty { try visibleFields.forEach(Credential.check(field:)); c.visibleFields = Swift.Set(visibleFields) }
            if anywhere { c.binding = AccountBinding() }
            if !apps.isEmpty || !sites.isEmpty { c.binding = try AccountBinding(apps: apps.isEmpty ? c.binding.apps : apps, sites: sites.isEmpty ? c.binding.sites : sites) }
            return c
        }

        /// Reads from the terminal without showing what is typed.
        static func hidden(_ prompt: String) throws -> String {
            var buffer = [CChar](repeating: 0, count: 4096)
            defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) } }
            guard readpassphrase(prompt, &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else { throw ViyError(.badRequest, "Can't read from the terminal.") }
            return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        }
    }

    struct Import: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add accounts from a JSON file, or - for standard input.",
            discussion: #"The file: {"onedrive": {"login": "…", "password": "…"}, "macos:ventura": {"login": "…", "password": "…", ".only_sites": ["login.example.com"]}}"#)
        @Argument var file: String
        @OptionGroup var common: Common
        func run() throws {
            let data: Data
            do { data = file == "-" ? FileHandle.standardInput.readDataToEndOfFile() : try Data(contentsOf: URL(filePath: file)) } catch { throw ViyError(.badRequest, "Can't read \(file).") }
            let all = try Self.parse(data), store = Credentials.store()
            try Self.save(all, store) { try Approval.loosen(account: $0) }
            common.done("Imported: \(all.keys.sorted().joined(separator: ", "))" + (file == "-" ? "" : "\nThe passwords are still in \(file). Delete it when you no longer need it."))
        }

        /// Whoever has the file could otherwise take the rules of an account away. All questions come before the first change.
        static func save(_ all: [String: Credential], _ store: any CredentialStore, loosen: (String) throws -> Void) throws {
            let sorted = all.sorted { $0.key < $1.key }
            for (name, c) in sorted { if let old = try store.read(name), c.isLooser(than: old) { try loosen(name) } }
            for (name, c) in sorted { try store.write(name, c) }
        }

        /// All or nothing: a mistake in one account stores none.
        static func parse(_ data: Data) throws -> [String: Credential] {
            guard case .object(let o)? = try? JSONDecoder().decode(JSONValue.self, from: data), !o.isEmpty else { throw ViyError(.badRequest, "The file is not a JSON object with accounts.", hint: "See: viy credentials import --help") }
            return try Dictionary(uniqueKeysWithValues: o.map { name, json in
                try Credential.check(account: name)
                do { return (name, try Credential(json: json)) } catch let e as ViyError { throw ViyError(e.code, "\(name): \(e.message)", hint: e.hint) }
            })
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove an account, or one field of it.")
        @Argument var account: String
        @Option(help: "Only this field.") var field: String?
        @Flag(help: "Also when it is the user of images or VMs.") var force = false
        @OptionGroup var common: Common
        func run() throws {
            let store = Credentials.store()
            var c = try store.find(account)
            let mayBeUser = MacAccount.mayBeUser(account, c)
            if let field, c.fields.removeValue(forKey: field) == nil { throw ViyError(.credentialNotFound, "The account \"\(account)\" has no field \"\(field)\".") }
            // Without its password the user of a VM is as good as gone.
            if !force, field == nil || c.fields.isEmpty || field == "password" { let known = try Swift.Set(store.names().keys); try Self.check(account, mayBeUser: mayBeUser, CredentialsCommand.use(common.home, known)) }
            guard let field else { try store.remove(account); return common.done("Removed \(account)") }
            c.fields.isEmpty ? try store.remove(account) : try store.write(account, c)
            common.done("Removed \(field) of \(account)")
        }

        /// Throws when something uses the account, and when nobody can tell. A disk that is away counts only for what can be the user of a VM.
        static func check(_ account: String, mayBeUser: Bool, _ use: AccountUse?) throws {
            let anyway = "To remove it all the same add --force."
            if let users = use?.users[account] {
                throw ViyError(.badRequest, "\(account) is still used by: \(AccountUse.words(users)). Nobody could log in there, or give permissions, without the password.", hint: anyway)
            }
            guard use == nil || use?.whole == false && mayBeUser else { return }
            throw ViyError(.badRequest, "Some VMs or images can't be looked at now, so nobody can say whether they use \(account). Nothing was removed.", hint: "Connect the disk they are on. " + anyway)
        }
    }
}

struct TypeCredential: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "type-credential", abstract: "Type a field of an account into the VM, without showing it.",
        discussion: """
        The value goes where the focus is, or into the element given with --ref. Secrets only go into password fields, and an account with
        --app or --site only there.
        A VM without guest tools can't tell its fields: there the account needs --allow-unchecked of viy credentials set.
          viy type-credential vm onedrive login --ref e1a-12
          viy type-credential vm macos password --submit      the user of the VM, for example on the lock screen
        """)
    @Argument var vm: String
    @Argument var account: String
    @Argument(help: "For example login, email, password or totp.") var field: String
    @Option(help: "Element that gets the focus first, as printed by: viy elements") var ref: String?
    @Flag(help: "Press Return at the end.") var submit = false
    @OptionGroup var common: Common
    func run() throws {
        let r: TypeCredentialResult = try VMClient(home: common.home, vm: vm)
            .call("vm.type_credential", TypeCredentialRequest(account: account, field: field, ref: ref, submit: submit), timeout: 120).result.decode()
        if common.json { return Output.json(r) }
        let place = [r.name.map { "\"\($0)\"" }, r.app].compactMap { $0 }.joined(separator: " of ")
        switch r.outcome {
        case .typed: print("Typed \(account).\(field)" + (place.isEmpty ? "" : " into \(place)") + (submit && !r.submitted ? "; the focus moved, so Return was not pressed" : "") + (r.checked == false ? "; nobody could see which field had the focus, so look at the screen" : ""))
        case .interrupted: print("Interrupted: the focus moved while typing. A part of the value may be left in \(place.isEmpty ? "the field" : place)."); throw ExitCode(1)
        }
    }
}
