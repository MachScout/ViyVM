import Foundation
import Security
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct CredentialTests {
    private func error(_ body: () throws -> Void) -> ViyError? { do { try body(); return nil } catch { return error as? ViyError } }

    @Test func secretsDoNotPrint() {
        let s = Secret("hunter2"), c = Credential(fields: ["password": s])
        var dumped = ""; dump(c, to: &dumped)
        for text in ["\(s)", String(reflecting: s), "\(c)", String(reflecting: c), "\([s])", "\(Optional(s) as Any)", dumped] { #expect(!text.contains("hunter2"), "\(text)") }
        #expect(!((s as Any) is any Encodable))
    }

    @Test func accountsRoundTripAsFlatJSON() throws {
        let json: JSONValue = .object(["login": .string("me"), "password": .string("p\"ä"), "allow_visible": .bool(true), "email": .string("")])
        let c = try Credential(json: json)
        #expect(c.fields == ["login": Secret("me"), "password": Secret("p\"ä")] && c.allowVisible)
        #expect(try Credential(json: c.json()) == c)
    }

    @Test func mistakesNameTheFieldAndNeverTheValue() {
        for (json, part) in [(JSONValue.object(["pin": .int(4711)]), "pin"), (.object(["bad field": .string("4711")]), "bad field"), (.object(["totp": .string("4711!")]), "totp"), (.string("4711"), "object")] {
            let e = error { _ = try Credential(json: json) }
            #expect(e?.code == .badRequest && e?.message.contains(part) == true && !"\(e!)".contains("4711"))
        }
        let e = error { _ = try Credential(fields: ["login": Secret("me")]).text("password", account: "a") }
        #expect(e?.code == .credentialNotFound && e?.hint?.contains("login") == true && !"\(e!)".contains("me\""))
    }

    @Test func macosMeansTheUserOfTheVM() throws {
        let store = InMemoryCredentialStore(), meta = VMMeta(origin: "ventura")
        func user(_ meta: VMMeta) throws -> String { try store.resolve("macos", vm: "test", meta: meta).fields["login"]!.reveal() }
        #expect(error { _ = try user(meta) }?.hint?.contains("macos:ventura") == true)
        func add(_ name: String) { store.write(name, Credential(fields: ["login": Secret(name)])) }
        add("macos"); #expect(try user(meta) == "macos")
        add("macos:ventura"); #expect(try user(meta) == "macos:ventura")
        add("macos:test"); #expect(try user(meta) == "macos:test")
        add("named"); var m = meta; m.macAccount = "named"; #expect(try user(m) == "named")
        #expect(error { _ = try store.resolve("other", vm: "test", meta: meta) }?.code == .credentialNotFound)
    }

    @Test func editsAreAllOrNothing() throws {
        let store = InMemoryCredentialStore(["a": Credential(fields: ["login": Secret("me"), "pin": Secret("4711")])])
        func edit(_ json: String, _ account: String = "a") throws -> CredentialSummary { try CredentialEdit(json: Data(json.utf8)).apply(to: store, account) }
        let s = try edit(#"{"set":{"password":"hunter2"},"remove":["pin"],"allowVisible":true,"rename":"b"}"#)
        #expect(s == CredentialSummary(account: "b", fields: ["login", "password"], allowVisible: true, allowUnchecked: false) && store.read("a") == nil)
        #expect(store.read("b") == Credential(fields: ["login": Secret("me"), "password": Secret("hunter2")], allowVisible: true))
        store.write("c", Credential(fields: ["login": Secret("other")]))
        let before = store.read("b")
        for bad in [#"{"rename":"c"}"#, #"{"new":true,"set":{"x":"hunter3"}}"#, #"{"remove":["nope"]}"#, #"{"remove":["login","password"]}"#, #"{"set":{"totp":"hunter3!"}}"#, #"{"set":{"bad field":"hunter3"}}"#,
                    #"{"set":{"x":""}}"#, #"{"set":{"x":4711}}"#, #"{"passwort":"hunter3"}"#, "hunter3", #"{"rename":"x/y"}"#] {
            let e = error { _ = try edit(bad, "b") }
            #expect(e != nil && !"\(e!)".contains("hunter3") && !"\(e!)".contains("4711"), "\(bad)")
            #expect(store.read("b") == before && store.read("c")?.fields["login"] == Secret("other"))
        }
        #expect(error { _ = try edit(#"{"set":{"x":"1"}}"#, "typo") }?.code == .credentialNotFound, "a mistyped name makes no new account")
        #expect(try edit(#"{"new":true,"set":{"x":"1"}}"#, "fresh").fields == ["x"])
    }

    @Test func editsGoThroughThePipeUnchanged() throws {
        var e = CredentialEdit(); e.new = true; e.set = ["password": Secret("p\"ä\n")]; e.remove = ["pin"]; e.rename = "z"; e.allowVisible = false; e.allowUnchecked = true
        let back = try CredentialEdit(json: e.json())
        #expect(back == e && !"\(e)".contains("ä"))
    }

    @Test func whatAPersonAllowedIsKeptApart() throws {
        for (visible, unchecked) in [(false, false), (true, false), (false, true), (true, true)] {
            let c = Credential(fields: ["x": Secret("1")], allowVisible: visible, allowUnchecked: unchecked)
            #expect(try Credential(json: c.json()) == c)
            let s = KeychainCredentialStore.summary("a", ["x"], KeychainCredentialStore.description(c))
            #expect(s.allowVisible == visible && s.allowUnchecked == unchecked)
        }
        let store = InMemoryCredentialStore(["a": Credential(fields: ["x": Secret("1")])])
        #expect(try CredentialEdit(json: Data(#"{"allowUnchecked":true}"#.utf8)).apply(to: store, "a").allowUnchecked == true && store.read("a")?.allowVisible == false)
    }

    @Test func whereItMayGoIsKeptToo() throws {
        var c = Credential(fields: ["x": Secret("1"), "code": Secret("2")]); c.visibleFields = ["code"]; c.confirm = true; c.binding = try AccountBinding(apps: ["com.apple.Safari"], sites: ["login.example.com"])
        #expect(try Credential(json: c.json()) == c && c.maySee("code") && !c.maySee("x"))
        let s = KeychainCredentialStore.summary("a", ["code", "x"], KeychainCredentialStore.description(c))
        #expect(s.visibleFields == ["code"] && s.confirm == true && s.places == ["com.apple.Safari", "https://login.example.com"] && s == CredentialSummary("a", c))
        #expect(s.notes == ["code may go into visible fields", "only for com.apple.Safari, https://login.example.com", "you confirm each time"])
        for bad in [#"{"x":"1",".only_sites":"a.example"}"#, #"{"x":"1",".only_sites":["//"]}"#, #"{"x":"1",".only_apps":["Safari"]}"#, #"{"x":"1",".confirm":"yes"}"#, #"{"x":"1","confirm":true}"#, #"{"x":"1","only_sites":["a.example"]}"#] {
            #expect(error { _ = try Credential(json: JSONDecoder().decode(JSONValue.self, from: Data(bad.utf8))) }?.code == .badRequest, "\(bad): a rule that can't be read must not become none")
        }
    }

    /// ViyVM 0.1.0 took these as names of fields.
    @Test func fieldsNamedLikeARuleStayFields() throws {
        let old: JSONValue = .object(["confirm": .string("4711"), "visible_fields": .string("a"), "only_apps": .string("b"), "only_sites": .string("c")])
        var c = try Credential(json: old)
        #expect(c.fields.count == 4 && c.fields["confirm"] == Secret("4711") && !c.confirm && c.binding.isEmpty)
        c.confirm = true; c.visibleFields = ["confirm"]; #expect(try Credential(json: c.json()) == c)
    }

    /// An agent with a shell can run `viy credentials edit` too. Only what lets values go further needs the person.
    @Test func onlyLooseningIsAsked() throws {
        struct No: Error {}
        var c = Credential(fields: ["x": Secret("1")]); c.binding = try AccountBinding(apps: ["com.apple.Terminal"], sites: ["a.example"])
        let store = InMemoryCredentialStore(["a": c, "free": Credential(fields: ["x": Secret("1")]), "asked": { var d = Credential(fields: ["x": Secret("1")]); d.confirm = true; return d }()])
        func asks(_ json: String, _ account: String = "a") throws -> Bool {
            let copy = InMemoryCredentialStore([account: try store.find(account)])
            do { try CredentialEdit(json: Data(json.utf8)).apply(to: copy, account) { throw No() }; return false } catch is No { #expect(try copy.find(account) == store.find(account)); return true }
        }
        for json in [#"{"allowVisible":true}"#, #"{"allowUnchecked":true}"#, #"{"visibleFields":["x"]}"#, #"{"apps":[],"sites":[]}"#, #"{"apps":["com.apple.Terminal","com.example.Other"]}"#, #"{"sites":["a.example","b.example"]}"#, #"{"sites":["*.a.example"],"rename":"b"}"#] {
            #expect(try asks(json), "\(json)")
        }
        #expect(try asks(#"{"confirm":false}"#, "asked"))
        for json in [#"{"set":{"x":"2"}}"#, #"{"confirm":true}"#, #"{"sites":[]}"#, #"{"allowVisible":false}"#] { #expect(try !asks(json), "\(json)") }
        #expect(try !asks(#"{"apps":["com.apple.Terminal"],"confirm":true}"#, "free"))
    }

    @Test func shownCodesLastWhileTheyAreLookedAt() throws {
        let c = Credential(fields: ["login": Secret("me"), "totp": Secret("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")]), t = Date(timeIntervalSince1970: 59)
        let s = try ShownCredential(c, account: "a", at: t)
        #expect(s.fields == ["login": "me"] && s.codes[0] == .init(code: "287082", until: Date(timeIntervalSince1970: 60)))
        let next = try TOTP(Secret("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")).code(at: t + 1)
        #expect(s.codes.count == 4 && s.codes.last!.until >= t + 90 && s.codes[1].code == next)
        #expect(try ShownCredential(c, only: "login", account: "a").codes.isEmpty)
        #expect(error { _ = try ShownCredential(c, only: "pin", account: "a") }?.code == .credentialNotFound)
        #expect(!String(decoding: try JSONEncoder().encode(s), as: UTF8.self).contains("GEZD"), "the setup key stays inside")
    }

    /// The test program has no signature of viy, so nothing here may reach the user's Keychain.
    @Test func withoutOurSignatureTheKeychainIsNotTouched() {
        let store = KeychainCredentialStore()
        #expect(!KeychainCredentialStore.hasOwnSignature)
        #expect(error { _ = try store.list() }?.code == .keychainUnavailable)
        #expect(error { _ = try store.read("a") }?.code == .keychainUnavailable)
        #expect(error { try store.write("a", Credential()) }?.code == .keychainUnavailable)
        #expect(error { try store.remove("a") }?.code == .keychainUnavailable)
    }

    @Test func aSilentKeychainDoesNotHoldUsUp() throws {
        let store = KeychainCredentialStore(timeout: 0.1, signed: { true })
        #expect(error { _ = try store.ask { Thread.sleep(forTimeInterval: 1); return (errSecSuccess, 1) } }?.code == .keychainUnavailable)
        #expect(try store.ask { (errSecSuccess, 1) } == 1)
        #expect(try store.ask { (errSecItemNotFound, 1) } == nil)
        #expect(error { _ = try store.ask { (errSecAuthFailed, 1) } }?.code == .keychainUnavailable)
    }
}

@Suite struct TOTPTests {
    /// RFC 6238, appendix B.
    @Test(arguments: [(59.0, "94287082", "46119246", "90693936"), (1111111109, "07081804", "68084774", "25091201"), (1111111111, "14050471", "67062674", "99943326"),
                      (1234567890, "89005924", "91819424", "93441116"), (2000000000, "69279037", "90698825", "38618901"), (20000000000, "65353130", "77737706", "47863826")])
    func rfc(_ time: Double, _ sha1: String, _ sha256: String, _ sha512: String) {
        func key(_ n: Int) -> Data { Data(String(repeating: "1234567890", count: 7).utf8.prefix(n)) }
        let t = Date(timeIntervalSince1970: time)
        #expect(TOTP(key: key(20), algorithm: .sha1, digits: 8).code(at: t) == sha1)
        #expect(TOTP(key: key(32), algorithm: .sha256, digits: 8).code(at: t) == sha256)
        #expect(TOTP(key: key(64), algorithm: .sha512, digits: 8).code(at: t) == sha512)
    }

    @Test func secretsAsSitesGiveThem() throws {
        let t = Date(timeIntervalSince1970: 59)
        // The key of the RFC in base32.
        #expect(try TOTP(Secret("gezd gnbv gy3t qojq gezd gnbv gy3t qojq")).code(at: t) == "287082")
        let full = try TOTP(Secret("otpauth://totp/Site:me?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8&period=60&issuer=Site"))
        #expect(full.digits == 8 && full.period == 60 && full.remaining(at: t) == 1)
        for bad in ["", "18!", "otpauth://hotp/x?secret=GEZDGNBV", "otpauth://totp/x", "otpauth://totp/x?secret=GEZDGNBV&digits=99", "otpauth://totp/x?secret=GEZDGNBV&algorithm=MD5"] {
            #expect(throws: ViyError.self) { try TOTP(Secret(bad)) }
        }
    }

    @Test func twoWritersOfTheTestFileKeepBothAccounts() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "viy-store-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(atPath: file.path + ".lock") }
        try await withThrowingTaskGroup(of: Void.self) { g in
            for n in 0..<40 { g.addTask { try FileCredentialStore(url: file).write("a\(n)", Credential(fields: ["login": Secret("x")])) } }
            try await g.waitForAll()
        }
        #expect(try FileCredentialStore(url: file).list().count == 40)
    }

    @Test func theFileOfTheTestImagesIsTheUserOfEveryVMAndIsOnlyRead() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "viy-store-\(UUID().uuidString).json"), text = Data(#"{"note": "n", "user": "u", "password": "p"}"#.utf8)
        defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(atPath: file.path + ".lock") }
        try text.write(to: file)
        let store = FileCredentialStore(url: file)
        #expect(try store.names() == ["macos": ["login", "password"]])
        #expect(try store.read("macos")?.fields["password"]?.reveal() == "p")
        #expect(throws: ViyError.self) { try store.write("site", Credential(fields: ["login": Secret("x")])) }
        #expect(try Data(contentsOf: file) == text)
    }
}
