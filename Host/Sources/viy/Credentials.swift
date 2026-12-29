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
        static let configuration = CommandConfiguration(abstract: "List the accounts and their fields, without values.")
        @OptionGroup var common: Common
        func run() throws {
            let all = try Credentials.store().list()
            if common.json { return Output.json(all) }
            if all.isEmpty { print("No accounts. Add one with: viy credentials set <account>") }
            for a in all { print("\(a.account): \(a.fields.joined(separator: ", "))" + (a.allowVisible == true ? " (may go into visible fields)" : "") + (a.allowUnchecked == true ? " (may go into VMs without guest tools)" : "")) }
        }
    }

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
            discussion: #"{"set": {"password": "…"}, "remove": ["pin"], "rename": "work", "allowVisible": false, "allowUnchecked": false}, and "new": true for an account that must not exist yet."#)
        @Argument var account: String
        @OptionGroup var common: Common
        func run() throws {
            guard isatty(STDIN_FILENO) == 0 else { throw ViyError(.badRequest, "The change comes from standard input.", hint: "In a terminal use: viy credentials set \(account)") }
            let now = try CredentialEdit(json: FileHandle.standardInput.readDataToEndOfFile()).apply(to: Credentials.store(), account)
            common.json ? Output.json(now) : common.done("Saved \(now.account): \(now.fields.joined(separator: ", "))")
        }
    }

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add or change an account. Asks for the values; secrets are not shown.",
            discussion: "An empty answer leaves the field as it is.")
        @Argument var account: String
        @Option(name: .customLong("field"), help: "Ask for this field; may be repeated. Default: login, email, password.") var fields: [String] = []
        @Flag(inversion: .prefixedNo, help: "Let secrets of this account go into fields that are not password fields, such as a terminal.") var allowVisible: Bool?
        @Flag(inversion: .prefixedNo, help: "Let secrets of this account go into VMs without guest tools, where ViyVM can't see which field has the focus.") var allowUnchecked: Bool?
        @OptionGroup var common: Common

        func run() throws {
            let store = Credentials.store()
            let old = try store.read(account)
            // Only changing the permission asks for nothing.
            let ask = fields.isEmpty ? ((allowVisible ?? allowUnchecked) != nil && old != nil ? [] : ["login", "email", "password"]) : fields
            guard ask.isEmpty || isatty(STDIN_FILENO) == 1 else { throw ViyError(.badRequest, "Values are typed in a terminal.", hint: "From a script use: viy credentials import -") }
            let new = try changed(old ?? Credential(), ask) { field in
                if Credential.isVisible(field) { print("\(field): ", terminator: ""); fflush(stdout); return readLine() ?? "" }
                return try Self.hidden("\(field): ")
            }
            guard !new.fields.isEmpty else { throw ViyError(.badRequest, "Nothing was entered; the account was not saved.") }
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
            discussion: #"The file: {"onedrive": {"login": "…", "password": "…"}, "macos:ventura": {"login": "…", "password": "…"}}"#)
        @Argument var file: String
        @OptionGroup var common: Common
        func run() throws {
            let data: Data
            do { data = file == "-" ? FileHandle.standardInput.readDataToEndOfFile() : try Data(contentsOf: URL(filePath: file)) } catch { throw ViyError(.badRequest, "Can't read \(file).") }
            let all = try Self.parse(data), store = Credentials.store()
            for (name, c) in all.sorted(by: { $0.key < $1.key }) { try store.write(name, c) }
            common.done("Imported: \(all.keys.sorted().joined(separator: ", "))" + (file == "-" ? "" : "\nThe passwords are still in \(file). Delete it when you no longer need it."))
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
        @OptionGroup var common: Common
        func run() throws {
            let store = Credentials.store()
            guard let field else { try store.remove(account); return common.done("Removed \(account)") }
            var c = try store.find(account)
            guard c.fields.removeValue(forKey: field) != nil else { throw ViyError(.credentialNotFound, "The account \"\(account)\" has no field \"\(field)\".") }
            c.fields.isEmpty ? try store.remove(account) : try store.write(account, c)
            common.done("Removed \(field) of \(account)")
        }
    }
}

struct TypeCredential: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "type-credential", abstract: "Type a field of an account into the VM, without showing it.",
        discussion: """
        The value goes where the focus is, or into the element given with --ref. Secrets only go into password fields.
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
