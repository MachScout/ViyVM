import Foundation
import Synchronization
import ViyCore
import ViyProtocol

/// Where accounts may go, with pages of a real server in Safari: an account for one site, a frame of another site in the page, a code with its own permission,
/// and a person who is asked only about what can be typed, and whose "always" is about one page.
/// The main thread only waits while another one makes a call for it, so the VM is never used by two at once.
struct PlaceChecks: @unchecked Sendable {
    let home: Home, vm: LiveVM
    static let site = "http://localhost", other = "http://127.0.0.1"
    /// Beside those of the scenario. Made up, the same for each run.
    static let accounts: [String: JSONValue] = {
        func account(_ more: [String: JSONValue]) -> JSONValue { .object(["login": .string("viy.place"), "password": .string("Kq4-place-word"), "code": .string("730184")].merging(more) { $1 }) }
        return ["bound": account([".only_sites": .array([.string(site)]), ".visible_fields": .array([.string("code")])]), "elsewhere": account([".only_sites": .array([.string("https://login.example.com")])]),
                "terminal": account([".only_apps": .array([.string("com.apple.Terminal")])]), "asked": account([".confirm": .bool(true)])]
    }()

    private func fields() throws -> [ElementInfo] { try vm.elements().elements.filter { $0.role == "TextField" } }
    private func field(_ name: String) throws -> String { try vm.until("field \(name)", 20) { try fields().first { $0.name?.hasPrefix(name) == true }?.ref } }
    private func call(_ account: String, _ field: String, _ ref: String?, as client: String? = nil) throws -> TypeCredentialResult {
        let c = try client.map { try VMClient(home: home, vm: vm.name, clientId: $0) } ?? vm.client!
        return try c.call("vm.type_credential", TypeCredentialRequest(account: account, field: field, ref: ref), timeout: 60).result.decode()
    }
    private func expect(_ what: String, _ code: ViyError.Code?, _ body: () throws -> Void) throws {
        let began = Date(), got = vm.code(body)
        guard got == code else { throw Failure("\(what): \(got?.rawValue ?? "typed"), expected \(code?.rawValue ?? "typed")") }
        vm.log(String(format: "%@: %@, %.1f s", what, got?.rawValue ?? "typed", Date().timeIntervalSince(began)))
    }
    private func typed(_ account: String, _ field: String, _ ref: String?, as client: String? = nil) throws {
        let r = try call(account, field, ref, as: client)
        guard r.outcome == .typed else { throw Failure("\(account).\(field): \(r.outcome.rawValue)") }
    }
    private func root(_ shell: String) throws -> ExecResult { try vm.client.call("vm.exec_root", JSONValue.object(["root": .bool(true), "shell": .string(shell)]), timeout: 60).result.decode() }
    private func open(_ address: String) throws {
        guard try vm.exec("/usr/bin/open", "-a", "Safari", address).status == 0 else { throw Failure("Safari") }
        _ = try vm.wait("the page", 30) { t in t.contains { $0.text.contains("Place page") } ? true : nil }
    }

    func run() throws {
        let page = """
        <title>Place</title><style>body,input{font:22px Helvetica}label{display:block;margin:12px}</style><p>Place page</p>
        <label>Name <input id=n autocomplete=off></label><label>Word <input id=w type=password autocomplete=off></label><label>Digits <input id=c autocomplete=off></label>
        <label>Second <input type=password autocomplete=off></label>
        <iframe src="\(Self.other)/viy-frame.html" width=600 height=90></iframe>
        """
        let frame = "<style>input{font:22px Helvetica}</style><label>Framed <input type=password autocomplete=off></label>"
        for (name, html) in [("viy-place", page), ("viy-frame", frame)] {
            let r = try root("echo \(Data(html.utf8).base64EncodedString()) | base64 -d > /Library/WebServer/Documents/\(name).html")
            guard r.status == 0 else { throw Failure("the page: \(r.errors)") }
        }
        let server = try root("apachectl start; for i in $(seq 100); do curl -sf -o /dev/null \(Self.site)/viy-place.html && exit 0; sleep 0.3; done; exit 1")
        guard server.status == 0 else { throw Failure("no web server in the VM: status \(server.status), \(server.output) \(server.errors)\n" + ((try? root("launchctl print system/org.apache.httpd | head -30; tail -5 /var/log/apache2/error_log; apachectl configtest 2>&1").output) ?? "")) }

        try open("\(Self.site)/viy-place.html")
        try expect("an account for this site", nil) { try typed("bound", "password", field("Word")) }
        try expect("its login", nil) { try typed("bound", "login", field("Name")) }
        try expect("a code that may be visible", nil) { try typed("bound", "code", field("Digits")) }
        try expect("the password of the same account beside it", .notSecureField) { try typed("bound", "password", field("Digits")) }
        try expect("an account for another site", .wrongPlace) { try typed("elsewhere", "password", field("Word")) }
        try expect("its login too", .wrongPlace) { try typed("elsewhere", "login", field("Name")) }
        try expect("an account for an application", .wrongPlace) { try typed("terminal", "password", field("Word")) }
        // By a click: on macOS 13 a field in a frame does not take the focus from Accessibility.
        let framed = try vm.until("the field in the frame", 20) { try fields().first { $0.name?.hasPrefix("Framed") == true }?.frame }
        try vm.input(.click(x: framed.x + framed.width / 2, y: framed.y + framed.height / 2), .wait(ms: 500))
        try expect("a frame of another site in the right page", .wrongPlace) { try typed("bound", "password", nil) }
        try expect("an account that its owner confirms", nil) { try typed("asked", "password", field("Word")) }

        try person()
        try open("\(Self.other)/viy-place.html")
        try expect("the same page from another address", .wrongPlace) { try typed("bound", "password", field("Word")) }
        let agent = "mcp-\(getpid())"
        try expect("\"always\" of one site on another: asked, no", .notApproved) { try answered(.no) { [self] in try typed("site", "password", field("Word"), as: agent) } }
        try home.changePolicy(vm.name) { $0 = Policy() }
    }

    /// The person is asked, and only about what can be typed.
    private func person() throws {
        let agent = "mcp-\(getpid())"
        try home.changePolicy(vm.name) { $0 = Policy(); $0[.accounts] = .ask }
        try expect("an ordinary field: refused, and nobody asked", .notSecureField) { try typed("site", "password", field("Digits"), as: agent) }
        try expect("a wrong site: refused, and nobody asked", .wrongPlace) { try typed("elsewhere", "password", field("Word"), as: agent) }
        guard try entries().isEmpty else { throw Failure("somebody was asked in vain") }
        try expect("asked, always", nil) { try answered(.always, about: ["application: Safari (com.apple.Safari)", "page from: \(Self.site)", "the password field"]) { [self] in try typed("site", "password", field("Word"), as: agent) } }
        try expect("the same site again: not asked", nil) { try typed("site", "password", field("Word"), as: agent) }
        guard try home.policy(vm.name).always == [Grant(account: "site", at: "com.apple.Safari / \(Self.site)")] else { throw Failure("the answer is not about the place") }
        // The agent moves the focus while the person thinks.
        try home.changePolicy(vm.name) { $0.always = [] }
        for (to, code) in [("Digits", ViyError.Code.notSecureField), ("Second", .wrongPlace)] { try expect("the focus moved to \(to) while the question was open", code) {
            try answered(.once, meanwhile: { _ = try vm.client.call("vm.element_action", JSONValue(encoding: ElementActionRequest(ref: field(to), action: .focus))) }) { [self] in
                let ref = try field("Word")
                _ = try vm.client.call("vm.element_action", JSONValue(encoding: ElementActionRequest(ref: ref, action: .focus)))
                _ = try VMClient(home: home, vm: vm.name, clientId: agent).call("vm.type_credential", TypeCredentialRequest(account: "site", field: "password"), timeout: 60)
            }
        } }
    }
    private func entries() throws -> [JournalEntry] { try home.journals(of: vm.name).first?.entries().filter { $0.action == "policy" && $0.params?["answer"]?.string != "deny" } ?? [] }

    /// The person answers a moment after the question came up.
    private func answered(_ a: Question.Answer, about: [String] = [], meanwhile: () throws -> Void = {}, _ body: @escaping @Sendable () throws -> Void) throws {
        let failure = Outcome(), done = DispatchSemaphore(value: 0)
        Thread.detachNewThread { do { try body() } catch { failure.error.withLock { $0 = error } }; done.signal() }
        let q = try vm.until("the question", 15) { QuestionBox(home).open().first { $0.vm == vm.name } }
        for text in about where !q.details.contains(text) { throw Failure("the question does not say \"\(text)\": \(q.details)") }
        try meanwhile()
        sleep(2)
        try vm.client.call("debug.person", ["what": "answer", "answer": a.rawValue])
        guard done.wait(timeout: .now() + 60) == .success else { throw Failure("the call did not end after the answer") }
        if let e = failure.error.withLock({ $0 }) { throw e }
    }
    private final class Outcome: Sendable { let error = Mutex<(any Error)?>(nil) }
}
