import ArgumentParser
import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import viy

@Suite struct CommandTests {
    private func actions(_ words: [String]) throws -> [InputAction] { try #require(try Viy.parseAsRoot(["input", "vm"] + words) as? Input).parsed() }

    @Test func wordsBecomeActions() throws {
        #expect(try actions(["click", "10", "20.5"]) == [.click(x: 10, y: 20.5)])
        #expect(try actions(["double", "1", "2"]) == [.click(x: 1, y: 2, count: 2)])
        #expect(try actions(["right", "1", "2"]) == [.click(x: 1, y: 2, button: .right)])
        #expect(try actions(["drag", "1", "2", "3", "4"]) == [.drag(x: 1, y: 2, toX: 3, toY: 4)])
        #expect(try actions(["scroll", "1", "2", "up"]) == [.scroll(x: 1, y: 2, direction: .up, amount: 5)])
        #expect(try actions(["type", "a b"]) == [.type("a b")])
        #expect(try actions(["--actions", #"[{"action":"key","keys":"return"}]"#]) == [.key("return")])
    }

    @Test(arguments: [[], ["click", "1"], ["click", "a", "b"], ["fly"], ["scroll", "1", "2", "in"], ["key", "a", "--actions", "[]"], ["--actions", "{"]])
    func badWordsAreExplained(words: [String]) {
        #expect { try actions(words) } throws: { ($0 as? ViyError)?.code == .badRequest }
    }

    @Test func theUserOfANewMachineComesInThreeWays() throws {
        func source(_ words: [String], _ input: String = "", _ warn: (String) -> Void = { _ in }) throws -> UserOptions.Source {
            let c = try #require(try Viy.parseAsRoot(["create", "v", "--ipsw", "14", "--auto"] + words) as? Create), p = Pipe()
            try p.fileHandleForWriting.write(contentsOf: Data(input.utf8)); try p.fileHandleForWriting.close()
            return try c.new.user.read(input: p.fileHandleForReading, warn: warn)
        }
        guard case .usual = try source([]) else { Issue.record("not the usual one"); return }
        guard case .named("work") = try source(["--credentials", "work"]) else { Issue.record("not by name"); return }
        guard case .typed(let a) = try source(["--account", "-"], #"{"user": "me", "password": "hunter2"}"#) else { Issue.record("not from the input"); return }
        #expect(a.user == "me" && a.password.reveal() == "hunter2")
        let f = FileManager.default.temporaryDirectory.appending(path: "viy-user-\(UUID().uuidString).json"); defer { try? FileManager.default.removeItem(at: f) }
        try Data("{}".utf8).write(to: f); chmod(f.path, 0o644)
        var said: [String] = []
        guard case .file(let g) = try source(["--account", f.path], "", { said.append($0) }) else { Issue.record("not the file"); return }
        #expect(g.path == f.path && said.count == 1 && said[0].contains("chmod 600"))
        #expect { _ = try source(["--account", "-"], "hunter2") } throws: { $0 is ViyError && !"\($0)".contains("hunter2") }
        for words in [["create", "v", "--ipsw", "14", "--account", "-"], ["create", "v", "--ipsw", "14", "--auto", "--account", "-", "--credentials", "a"], ["image", "import", "/a", "b", "--credentials", "a"], ["image", "import", "/a", "b", "--accessibility"]] {
            #expect(throws: (any Error).self) { try Viy.parseAsRoot(words) }
        }
        #expect((try Viy.parseAsRoot(["image", "import", "/a", "b", "--install-tools", "--credentials", "a"]) as? ImageCommand.Import)?.user.credentials == "a")
    }

    @Test func onlyOneIdentityChoice() throws {
        #expect(throws: (any Error).self) { try Viy.parseAsRoot(["clone", "a", "b", "--new-identity", "--ecid", "0x1"]) }
        #expect((try Viy.parseAsRoot(["clone", "a", "b", "--ecid", "0x1", "--json"]) as? Clone)?.common.json == true)
    }

    /// And what was not told is not marked as told.
    @Test func aProgramIsNotRemindedOfAPassword() throws {
        for json in [false, true] {
            let c = try #require(try Viy.parseAsRoot(["clone", "a", "b"] + (json ? ["--json"] : [])) as? Clone)
            var asked = 0
            #expect(c.common.accountNote("b") { _, _ in asked += 1; return "note" } == (json ? nil : "note") && asked == (json ? 0 : 1))
        }
    }

    /// A file with the same values would otherwise take the rules away.
    @Test func importingAsksBeforeARuleIsLost() throws {
        let plain = Credential(fields: ["password": Secret("x")]); var ruled = plain; ruled.confirm = true
        let store = InMemoryCredentialStore(["a": plain, "b": ruled]); var asked: [String] = []
        #expect(throws: ViyError.self) { try CredentialsCommand.Import.save(["a": ruled, "b": plain, "c": plain], store) { asked.append($0); throw ViyError(.userRefused, "no") } }
        #expect(asked == ["b"] && store.read("a") == plain && store.read("b") == ruled && store.read("c") == nil)
        try CredentialsCommand.Import.save(["a": ruled, "b": plain], store) { _ in }
        #expect(store.read("a") == ruled && store.read("b") == plain)
    }

    @Test func anAccountInUseIsNotRemoved() throws {
        let t = Home(url: FileManager.default.temporaryDirectory.appending(path: "viy-use-\(UUID().uuidString.prefix(8))")); defer { try? FileManager.default.removeItem(at: t.url) }
        func refused(_ a: String, _ u: AccountUse?, login: String = "me@example.com") -> Bool { do { try CredentialsCommand.Remove.check(a, mayBeUser: MacAccount.mayBeUser(a, Credential(fields: ["login": Secret(login)])), u); return false } catch { return true } }
        #expect(refused("macos:a", nil) && refused("mail", nil), "nobody could look")
        #expect(refused("macos:a", AccountUse(t, known: ["macos:a"])) && !refused("mail", AccountUse(t, known: ["mail"])) && refused("work", AccountUse(t, known: ["work"]), login: "ann"), "the folder is away")
        try FileManager.default.createDirectory(at: t.url, withIntermediateDirectories: true)
        #expect(!refused("macos:a", AccountUse(t, known: ["macos:a"])))
        try FileManager.default.createDirectory(at: t.buildsFolder.appending(path: "a"), withIntermediateDirectories: true)
        #expect(refused("macos:a", AccountUse(t, known: ["macos:a"])))
    }

    @Test func whereAnAccountMayGo() throws {
        func changed(_ words: [String], _ old: Credential) throws -> Credential { try #require(try Viy.parseAsRoot(["credentials", "set", "a"] + words) as? CredentialsCommand.Set).changed(old, []) { _ in Issue.record("asked for a value"); return "" } }
        let old = Credential(fields: ["password": Secret("x")]), bound = try changed(["--site", "a.example", "--site", "*.b.example", "--app", "com.apple.Terminal", "--visible-field", "code", "--confirm"], old)
        #expect(bound.binding.sites == ["https://*.b.example", "https://a.example"] && bound.binding.apps == ["com.apple.Terminal"] && bound.visibleFields == ["code"] && bound.confirm && bound.fields == old.fields)
        #expect(try changed(["--allow-visible"], bound).binding == bound.binding, "what is not named stays")
        #expect(try changed(["--anywhere", "--no-visible-fields", "--no-confirm"], bound) == old)
        for bad in [["--anywhere", "--app", "a.b"], ["--no-visible-fields", "--visible-field", "x"]] { #expect(throws: (any Error).self) { try Viy.parseAsRoot(["credentials", "set", "a"] + bad) } }
        #expect(throws: ViyError.self) { try changed(["--site", "x y"], old) }
    }

    @Test func savedStateOptions() throws {
        #expect(try Viy.parseAsRoot(["save", "vm"]) is Save)
        #expect((try Viy.parseAsRoot(["clone", "a", "b", "--no-state"]) as? Clone)?.noState == true)
        #expect(try Viy.parseAsRoot(["pause", "vm"]) is Pause && Viy.parseAsRoot(["resume", "vm"]) is Resume)
        #expect((try Viy.parseAsRoot(["start", "a", "--recovery", "--wait"]) as? Start)?.recovery == true)
        #expect(throws: (any Error).self) { try Viy.parseAsRoot(["start", "a", "--recovery", "--first-boot-account", "a.json"]) }
        #expect((try Viy.parseAsRoot(["start", "a", "--fresh"]) as? Start)?.fresh == true)
    }

    @Test func readyImages() throws {
        let r = try #require(try Viy.parseAsRoot(["image", "ready", "sequoia", "--net"]) as? Ready)
        #expect(r.image == "sequoia" && r.name == nil && r.net)
        #expect((try Viy.parseAsRoot(["image", "ready", "sequoia", "quick"]) as? Ready)?.name == "quick")

        let home = Home(url: FileManager.default.temporaryDirectory.appending(path: "viy-ready-\(UUID().uuidString.prefix(8))"))
        defer { try? FileManager.default.removeItem(at: home.url) }
        let mark = ReadyMark(image: "a", use: "", key: "k")
        #expect(try Ready.look(home, "a-ready", mark) == .nothing)
        let url = home.folder(.images).appending(path: "a-ready")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var b = VMBundle(url: url, config: VMConfig(hardwareModel: MachineIdentity.v1Model(), machineIdentifier: MachineIdentity.identifier(ecid: 1), macAddress: "02:00:00:00:00:01", cpuCount: 2, cpuCountMin: 2, memorySize: 4 << 30, memorySizeMin: 4 << 30), meta: VMMeta())
        func found(_ ready: ReadyMark?) throws -> Ready.Found { b.meta.ready = ready; try b.save(); return try Ready.look(home, "a-ready", mark) }
        // Whatever a person has under this name stays; so does what belongs to tests or to another image.
        for other in [nil, ReadyMark(image: "b", use: "", key: "k"), ReadyMark(image: "a", use: "", key: "k", tests: true)] {
            #expect { try found(other) } throws: { ($0 as? ViyError)?.code == .vmExists }
        }
        #expect(try found(mark) == .old, "without its state it is not ready")
        try Data().write(to: b.savedState)
        #expect(try found(mark) == .fits)
        #expect(try found(ReadyMark(image: "a", use: "", key: "j")) == .old)
    }

    @Test func networkCommands() throws {
        #expect((try Viy.parseAsRoot(["start", "a", "--net"]) as? Start)?.net == true)
        let s = try #require(try Viy.parseAsRoot(["net", "set", "a", "--preset", "3g", "--no-offline"]) as? Net.Set)
        #expect(s.preset == .threeG && s.offline == false && s.forcePlainDns == nil)
        #expect((try Viy.parseAsRoot(["net", "dns", "a", "x.com", "10.0.0.1", "10.0.0.2"]) as? Net.DNS)?.answer.count == 2)
        #expect(try #require(try Viy.parseAsRoot(["wait", "a", "--connection", "x.com"]) as? Wait).list() == [.init(.connection, host: "x.com")])
    }

    @Test func registryCommands() throws {
        let push = try #require(try Viy.parseAsRoot(["image", "push", "a", "r.lan/a:1", "--piece", "16"]) as? ImageCommand.Push)
        #expect(push.name == "a" && push.reference == "r.lan/a:1" && push.pieceMB == 16 && !push.connection.insecure)
        #expect((try Viy.parseAsRoot(["image", "push", "a", "r.lan/a:1"]) as? ImageCommand.Push)?.pieceMB == 64)
        let pull = try #require(try Viy.parseAsRoot(["image", "pull", "r.lan/a:1", "--name", "b", "--replace", "--insecure"]) as? ImageCommand.Pull)
        #expect(pull.name == "b" && pull.replace && pull.connection.insecure)
        #expect((try Viy.parseAsRoot(["registry", "login", "r.lan", "--user", "ci"]) as? RegistryCommand.Login)?.user == "ci")
        #expect(try Viy.parseAsRoot(["registry", "logout", "r.lan"]) is RegistryCommand.Logout)
    }

    @Test func runIsHiddenButWorks() throws {
        #expect(!Viy.helpMessage().contains("Run a VM in this process"))
        #expect(try Viy.parseAsRoot(["run", "vm"]) is Run)
    }
}

@Suite struct CredentialCommandTests {
    private func set(_ words: String...) throws -> CredentialsCommand.Set { try CredentialsCommand.Set.parse(words) }

    @Test func emptyAnswersKeepWhatIsThere() throws {
        let old = Credential(fields: ["login": Secret("me"), "password": Secret("old")])
        let new = try set("acc").changed(old, ["login", "email", "password"]) { $0 == "password" ? "new" : "" }
        #expect(new.fields == ["login": Secret("me"), "password": Secret("new")])
        #expect(try set("acc", "--allow-visible").changed(old, []) { _ in "" }.allowVisible)
        let unchecked = try set("acc", "--allow-unchecked").changed(old, []) { _ in "" }
        #expect(unchecked.allowUnchecked && !unchecked.allowVisible)
        #expect(throws: ViyError.self) { try set("a/b").changed(old, []) { _ in "" } }
        #expect(throws: ViyError.self) { try set("acc").changed(old, ["totp"]) { _ in "not a secret!" } }
    }

    @Test func importIsAllOrNothing() throws {
        let good = try CredentialsCommand.Import.parse(Data(#"{"one": {"login": "a", "password": "b"}, "macos:v": {"password": "c"}}"#.utf8))
        #expect(good.keys.sorted() == ["macos:v", "one"] && good["one"]?.fields["password"] == Secret("b"))
        for bad in ["", "[]", "{}", #"{"one": {"login": 5}}"#, #"{"one": "hunter2"}"#] {
            #expect { _ = try CredentialsCommand.Import.parse(Data(bad.utf8)) } throws: { !"\($0)".contains("hunter2") && $0 is ViyError }
        }
    }
}

@Suite struct WorkCommandTests {
    @Test func inputByNameAndRest() throws {
        let a = try #require(try Viy.parseAsRoot(["input", "vm", "click", "Save As…"]) as? Input).parsed()
        #expect(a == [.clickElement(.init(name: "Save As…"))])
        #expect(throws: ViyError.self) { try (Viy.parseAsRoot(["input", "vm", "click", "100"]) as? Input)?.parsed() }
        #expect(try wait("--still") == [.init(.still)] && wait("--window", "TextEdit", "--still") == [.init(.window, app: "TextEdit"), .init(.still)])
    }
    private func wait(_ words: String...) throws -> [WaitCondition] { try #require(try Viy.parseAsRoot(["wait", "vm"] + words) as? Wait).list() }

    @Test func pathsInTheVMAreToldApart() {
        #expect(Copy.remote("vm:~/a.txt")?.path == "~/a.txt" && Copy.remote("vm:/a:b")?.vm == "vm")
        for local in ["/a/b:c", "a.txt", ":x", "./vm:x"] { #expect(Copy.remote(local) == nil, "\(local)") }
        #expect(Copy.local("/tmp/x/") == "/tmp/x/" && Copy.local("/tmp/x") == "/tmp/x" && Copy.local("a").hasPrefix("/"))
    }

    @Test func optionsBecomeConditions() throws {
        #expect(try wait("--window", "TextEdit", "--title", "Notes") == [.init(.window, app: "TextEdit", title: "Notes")])
        #expect(try wait("--element", "Save", "--role", "Button", "--gone") == [.init(.element, gone: true, role: "Button", name: "Save")])
        #expect(try wait("--row", "curl", "--element", "Allow") == [.init(.element, name: "Allow", row: "curl")] && wait("--row", "curl", "--gone") == [.init(.element, gone: true, row: "curl")])
        #expect(try wait("--text", "Hi", "--app", "Safari") == [.init(.text, text: "Hi"), .init(.app, app: "Safari")])
        #expect(try wait("--event", "window.opened", "--app", "Safari") == [.init(.event, app: "Safari", event: .windowOpened)])
        #expect(try wait("--conditions", #"[{"kind":"text","text":"x"}]"#) == [.init(.text, text: "x")])
    }

    @Test(arguments: [[], ["--event", "none"], ["--conditions", "{"], ["--conditions", "[]", "--text", "x"]])
    func badConditionsAreExplained(words: [String]) {
        #expect { try (Viy.parseAsRoot(["wait", "vm"] + words) as? Wait)?.list() } throws: { ($0 as? ViyError)?.code == .badRequest }
    }

    @Test func theCommandAfterDashesIsKept() throws {
        let e = try #require(try Viy.parseAsRoot(["exec", "vm", "--timeout", "5", "--", "/bin/ls", "-l", "--json"]) as? Exec)
        #expect(e.command == ["/bin/ls", "-l", "--json"] && e.timeout == 5 && !e.common.json)
    }
}
