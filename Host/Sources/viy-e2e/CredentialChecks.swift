import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// Typing accounts into a page, the lock screen and the login screen, with and without Accessibility.
/// Afterwards the passwords are searched for in everything that was logged, answered, or sent to the guest tools.
func credentials(_ home: Home, _ image: String) throws {
    let update = ProcessInfo.processInfo.environment["VIY_UPDATE"] == "1", user = try testAccount(home), ax = image.hasSuffix("-ax")
    let tools = LiveVM.viy.deletingLastPathComponent().appending(path: "ViyGuestTools.img")
    let folder = FileManager.default.temporaryDirectory.appending(path: "viy-credentials-\(getpid())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }

    // Made up for this run. The accounts go to a file of the check, never to the user's Keychain.
    let login = "viy.\(Int.random(in: 1000...9999))@example.test"
    let password = "Zq7#" + String((0..<12).map { _ in "abcdefghkmnpqrstuvwxyzABCDEFGHKMNPQRSTUVWXYZ23456789!%".randomElement()! })
    let accounts: JSONValue = .object((ax ? PlaceChecks.accounts : [:]).merging(["site": .object(["login": .string(login), "password": .string(password), "totp": .string("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")]),
                                       "macos:\(image)": .object(["login": .string(user.user), "password": .string(user.password.reveal())])]) { $1 })
    let store = folder.appending(path: "accounts.json")
    guard FileManager.default.createFile(atPath: store.path, contents: try JSONEncoder().encode(accounts), attributes: [.posixPermissions: 0o600]) else { throw Failure("can't write the test accounts") }
    setenv("VIY_TEST_CREDENTIALS", store.path, 1); setenv("VIY_RECORD", folder.path, 1)
    // The person says yes to what asks for Touch ID.
    setenv("VIY_TEST_APPROVAL", "yes", 1)

    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("cred", image))) { vm in
        try vm.start(disks: update ? [tools] : [], waitForGuest: true); try vm.waitDesktop()
        if update { try vm.updateTools(user) }
        guard try vm.until("guest tools", 10, { try vm.status().accessibility }) == ax else { throw Failure("accessibility is not as the image says") }

        func type(_ account: String, _ field: String, ref: String? = nil, submit: Bool = false) throws -> TypeCredentialResult {
            let began = Date()
            let r: TypeCredentialResult = try vm.client.call("vm.type_credential", TypeCredentialRequest(account: account, field: field, ref: ref, submit: submit), timeout: 60).result.decode()
            vm.log(String(format: "%@.%@: %@ into \"%@\" of %@, secure %@, %.1f s", account, field, r.outcome.rawValue, r.name ?? "", r.app ?? "?", "\(r.secure)", Date().timeIntervalSince(began)))
            return r
        }
        func refused(_ what: String, _ code: ViyError.Code, _ body: () throws -> TypeCredentialResult) throws {
            let got = vm.code { _ = try body() }
            guard got == code else { throw Failure("\(what): \(got?.rawValue ?? "typed"), expected \(code.rawValue)") }
            vm.log("\(what): refused, \(code.rawValue)")
        }
        func shows(_ what: String, _ seconds: Double = 8, _ fits: (String) -> Bool) throws { try vm.wait(what, seconds) { t in t.contains { fits($0.text) } ? true : nil } }
        /// Focuses a field: by a ref with Accessibility, else by a click on its label.
        func focus(_ name: String) throws -> String? {
            if ax { return try vm.until("field \(name)", 15) { try vm.elements().elements.first { $0.role == "TextField" && $0.name == name }?.ref } }
            let label = try vm.wait("label \(name)", 15) { $0.first { $0.text.hasPrefix(name) } }
            try vm.input(.click(x: label.frame.x + 12, y: label.center.y), .wait(ms: 500))
            return nil
        }

        try openPage(vm, login: login, password: password, next: ax ? "t" : "m")
        try shows("page", 30) { $0.contains("Nothing yet") }
        let mail = try focus("Mail")
        try refused("password into an ordinary field", .notSecureField) { try type("site", "password", ref: mail) }
        try refused("unknown account", .credentialNotFound) { try type("nobody", "password") }
        try refused("unknown field", .credentialNotFound) { try type("site", "pin") }
        try shows("nothing was typed") { $0.contains("No keys yet") }

        // The code first: the login has to replace it.
        guard try type("site", "totp", ref: mail).outcome == .typed else { throw Failure("totp") }
        try shows("six characters") { $0.contains("Mail has 6") }
        let first = try type("site", "login", ref: mail)
        guard first.outcome == .typed, !first.secure, !first.submitted, first.app == "Safari", !ax || first.name == "Mail" else { throw Failure("login: \(first)") }
        let second = try type("site", "password", ref: focus("Secret"), submit: true)
        guard second.outcome == .typed, second.secure, second.submitted else { throw Failure("password: \(second)") }
        try shows("the page accepts both") { $0.contains("Signed in") }

        // The page moves the focus after four characters.
        let moved = try type("site", "password", ref: focus("Short"), submit: true)
        guard moved.outcome == .interrupted, !moved.submitted else { throw Failure("moved focus: \(moved)") }
        let strays = try vm.wait("characters in the wrong field", 5) { t in t.lazy.compactMap { $0.text.firstMatch(of: /Strays (\d+|O)/).map { Int($0.1) ?? 0 } }.first }
        vm.log("characters after the focus moved: \(strays)")
        guard strays <= 1 else { throw Failure("\(strays) characters went into another field") }

        // What the guest shows comes back without the value.
        if ax {
            let value = try vm.elements().elements.first { $0.name == "Mail" }?.value
            guard value?.string?.hasPrefix("‹site.login›") == true else { throw Failure("the login came back in the elements") }
        }
        let half = login.index(login.startIndex, offsetBy: 7)
        let echo = try vm.exec("/bin/sh", "-c", "printf '%s%s' '\(login[..<half])' '\(login[half...])'")
        guard echo.output == "‹site.login›" else { throw Failure("the login came back from a command") }
        vm.log("the login is replaced in answers")

        if ax { try PlaceChecks(home: home, vm: vm).run() }

        func locked() throws -> Bool { try vm.exec("/bin/sh", "-c", "ioreg -n Root -d1 | grep -c CGSSessionScreenIsLocked").output.hasPrefix("1") }
        try vm.input(.key("ctrl+cmd+q"))
        _ = try vm.until("locked", 8) { try locked() ? true : nil }
        sleep(2)
        guard try type("macos", "password", submit: true).outcome == .typed else { throw Failure("lock screen") }
        _ = try vm.until("unlocked", 10) { try locked() ? nil : true }

        // The login screen: only the daemon is there.
        sleep(1)
        // Safari would ask about the filled in form and hold the logout.
        _ = try vm.exec("/usr/bin/pkill", "-9", "-x", "Safari")
        try vm.waitDesktop(20)
        try vm.input(.key("cmd+option+shift+q"))
        _ = try vm.until("logged out", 40) { try vm.status().guest["session"] == nil ? true : nil }
        let secure = try vm.until("login screen takes the password", 30) { () -> TypeCredentialResult? in
            do { return try type("macos", "password", submit: true) } catch let e as ViyError where [.notSecureField, .guestNotConnected, .timeout].contains(e.code) { return nil }
        }
        guard secure.outcome == .typed, secure.secure else { throw Failure("login screen: \(secure)") }
        _ = try vm.until("logged in again", 60) { try vm.status().guest["session"] != nil ? true : nil }

        let guestLog = try vm.exec("/bin/sh", "-c", "cat /tmp/com.machscout.viyvm.guest-tools*.log /var/log/*viy* 2>/dev/null; true").output
        let runLog = try Data(contentsOf: home.url.appending(path: "vms/\(vm.name)/run.log"))
        try vm.stop()

        var places: [String: Data] = ["guest log": Data(guestLog.utf8), "run.log": runLog]
        for name in ["guest.sent", "guest.received", "client.sent"] { places[name] = try Data(contentsOf: folder.appending(path: name)) }
        for (name, data) in places.sorted(by: { $0.key < $1.key }) {
            for (what, value) in [("password", password), ("password of the user", user.password.reveal())] where data.range(of: Data(value.utf8)) != nil { throw Failure("the \(what) is in \(name)") }
            vm.log("no password in \(name), \(data.count) bytes")
        }
        // The guest shows the login, but only answers to clients may be without it; it must not be sent by us.
        guard places["client.sent"]!.range(of: Data(login.utf8)) == nil else { throw Failure("the login is in an answer") }
        guard places["guest.received"]!.range(of: Data(login.utf8)) != nil else { throw Failure("the recording misses what the guest said") }
        guard runLog.range(of: Data("credential site.password: typed".utf8)) != nil else { throw Failure("typing is not in the log") }
    }
}

/// The page knows its accounts only by a checksum, so that the values never go through the guest tools.
func openPage(_ vm: LiveVM, login: String, password: String, next: String) throws {
    func sum(_ s: String) -> UInt32 { s.utf8.reduce(2166136261) { ($0 ^ UInt32($1)) &* 16777619 } }
    let html = """
    <title>ViyVM sign in</title><style>body,input,button{font:24px Helvetica}label,p{display:block;margin:14px}</style>
    <form onsubmit="show('o', sum(m.value) == \(sum(login)) && sum(p.value) == \(sum(password)) ? 'Signed in' : 'Refused'); return false">
    <label>Mail <input id=m autocomplete=off></label><label>Secret <input id=p type=password autocomplete=off></label><button>Send</button></form>
    <label>Short <input id=s type=password autocomplete=off></label><label>Tail <input id=t type=password autocomplete=off></label>
    <p id=o>Nothing yet</p><p id=k>No keys yet</p><p id=l>Mail has 0</p><p id=x>Strays 0</p>
    <script>
    const [m, p, s, t] = ['m', 'p', 's', 't'].map(i => document.getElementById(i)), next = \(next)
    let keys = 0, strays = 0, moved = false
    function show(id, text) { document.getElementById(id).textContent = text }
    function sum(v) { let h = 2166136261; for (const c of v) h = Math.imul(h ^ c.charCodeAt(0), 16777619); return h >>> 0 }
    document.addEventListener('input', e => {
      show('k', 'Keys ' + ++keys)
      if (moved && e.target == next) show('x', 'Strays ' + ++strays)
      if (e.target == s && s.value.length == 4) { moved = true; next.focus() }
      show('l', 'Mail has ' + m.value.length)
    })
    </script>
    """
    let file = "/Users/Shared/viy-sign-in.html"
    let r = try vm.exec("/bin/sh", "-c", "echo \(Data(html.utf8).base64EncodedString()) | base64 -d > \(file); open -a Safari \(file)")
    guard r.status == 0 else { throw Failure("Safari: \(r)") }
}
