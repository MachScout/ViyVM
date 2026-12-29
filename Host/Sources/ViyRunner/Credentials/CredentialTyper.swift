import Foundation
import ViyCore
import ViyProtocol

/// Types a value key by key and asks before every key whether the focus is still where it was.
@MainActor struct CredentialTyper {
    var focus: (_ ref: String?) async throws -> FocusInfo
    var press: ([InputStep]) async throws -> Void
    /// A password field turns on secure input a moment after it got the focus.
    var patience = Duration.seconds(1.5)
    var loginPause = Duration.seconds(2)
    static let afterSelecting = 250
    /// Only used for its keys, never for the position of anything.
    private let plan = InputPlan(width: 1, height: 1, naturalScrolling: true)

    init(focus: @escaping (_ ref: String?) async throws -> FocusInfo, press: @escaping ([InputStep]) async throws -> Void) { self.focus = focus; self.press = press }

    func type(_ value: Secret, _ r: TypeCredentialRequest, allowVisible: Bool) async throws -> TypeCredentialResult {
        let keys = try keys(value, r)
        var first = try await focus(r.ref)
        let end = ContinuousClock.now + patience
        while !first.secureInput, first.field?.secure ?? !first.accessibility, !allowVisible, !Credential.isVisible(r.field), r.field != Credential.totp, .now < end {
            try await Task.sleep(for: .milliseconds(50))
            first = try await focus(r.ref)
        }
        // The login screen turns it on before its field takes keys, and a password without its first letters is a wrong one.
        if first.loginScreen, first.secureInput {
            let ready = ContinuousClock.now + loginPause
            while .now < ready { try await Task.sleep(for: .milliseconds(100)) }
            first = try await focus(r.ref)
        }
        try FieldPolicy.check(first, field: r.field, allowVisible: allowVisible, ref: r.ref != nil)
        var out = TypeCredentialResult(outcome: .typed, app: first.app?.name, name: first.field?.name, secure: first.field?.secure ?? first.secureInput, submitted: false)

        // No answer counts as moved: typing blind is what must not happen.
        let token = first.token
        func stays() async -> Bool { (try? await focus(nil))?.token == token }

        // Where the whole text is not a field, as in a terminal, there is nothing to replace.
        if first.field == nil || first.field?.editable == true {
            guard await stays() else { out.outcome = .interrupted; return out }
            // Applications select a moment later. A key that comes before that would be selected too, and lost.
            try await press(plan.steps([.key("cmd+a"), .wait(ms: Self.afterSelecting)]))
        }
        for key in keys {
            guard await stays() else { out.outcome = .interrupted; return out }
            try await press(key)
        }
        if r.submit == true, await stays() { try await press(plan.steps([.key("return")])); out.submitted = true }
        return out
    }

    /// Without a look at the focus, because nobody can tell it or nobody wants it checked.
    func typeUnchecked(_ value: Secret, _ r: TypeCredentialRequest) async throws -> TypeCredentialResult {
        let keys = try keys(value, r)
        try await press(plan.steps([.key("cmd+a"), .wait(ms: Self.afterSelecting)]))
        for key in keys { try await press(key) }
        if r.submit == true { try await press(plan.steps([.key("return")])) }
        return TypeCredentialResult(outcome: .typed, secure: false, submitted: r.submit == true, checked: false)
    }

    /// Checked before the first key. Which character it is would already tell something about the value.
    private func keys(_ value: Secret, _ r: TypeCredentialRequest) throws -> [[InputStep]] {
        try value.reveal().map { c in
            guard Keymap.characters[c] != nil, c != "\n", c != "\t" else {
                throw ViyError(.unmappedCharacter, "\(r.account).\(r.field) can't be typed on the US keyboard. Nothing was typed.")
            }
            return try plan.steps([.type(String(c))])
        }
    }
}

enum CredentialMethods {
    @MainActor static func type(_ params: JSONValue, _ host: VMHost) async throws -> JSONValue {
        let r: TypeCredentialRequest = try params.decode(), account = try await account(r, host)
        return try await host.inOrder { try await JSONValue(encoding: typeNow(r, account, host, check: FieldCheck(host))) }
    }

    /// What the person chose in the window. An agent's wait may still hold the turn; when it ends, the person may have given control back,
    /// and the agent may have moved the focus into a field of its own.
    @MainActor static func typeForPerson(_ r: TypeCredentialRequest, _ host: VMHost) async throws {
        let period = host.control.period, check = FieldCheck(host), place = check == .on ? try await host.focus(nil).token : nil, account = try await account(r, host)
        try await host.inOrder {
            let stays = check == .on ? try await host.focus(nil).token == place : true
            guard stays, host.control.holds(since: period) else {
                throw ViyError(.notSecureField, "Control was given back or the focus moved before the text could be typed. Nothing was typed.", hint: "Take control, click the field and choose the account again.")
            }
            _ = try await Control.$trusted.withValue(true) { try await typeNow(r, account, host, check: check == .impossible ? .off : check) }
        }
    }

    /// Throws when there is no such account or field.
    @MainActor static func account(_ r: TypeCredentialRequest, _ host: VMHost) async throws -> Credential {
        // Off the main actor: a locked Keychain takes its time.
        let (store, name, meta) = (host.credentials, host.bundle.name, host.bundle.meta)
        let account = try await Task.detached { try store.resolve(r.account, vm: name, meta: meta) }.value
        _ = try account.text(r.field, account: r.account)
        return account
    }

    /// For a job that has its turn already. Those of ViyVM itself, such as permissions, always check the field.
    @MainActor static func typeNow(_ r: TypeCredentialRequest, _ account: Credential, _ host: VMHost, check: FieldCheck = .on) async throws -> TypeCredentialResult {
        // Focusing is an action too, and a person may have taken control while this waited for its turn.
        try host.mustAct()
        try check.allow(r, account)
        if let ref = r.ref {
            await HitLog.current?.ref(ref, host)
            let _: ElementActionResult = try await host.guest.call(.session, "element.act", JSONValue(encoding: ElementActionRequest(ref: ref, action: .focus)), timeout: 10).decode()
        } else { await HitLog.current?.focus(1, host) }
        if r.field == Credential.totp, let code = try? TOTP(account.fields[r.field]!) {
            // A code that ends while it is typed would be refused.
            let left = code.remaining(at: Date())
            if left < 3 { try await Task.sleep(for: .seconds(left + 0.1)) }
        }
        let value = try account.text(r.field, account: r.account)
        // Known from here on, so that no answer gives it away, not even while it is typed.
        host.redactor.add(value, account: r.account, field: r.field)
        let typer = CredentialTyper(focus: { try await host.focus($0) }, press: { try await host.press($0) })
        let result: TypeCredentialResult
        do { result = try await check == .on ? typer.type(value, r, allowVisible: account.allowVisible) : typer.typeUnchecked(value, r) } catch {
            log("credential \(r.account).\(r.field): refused, \((error as? ViyError)?.code.rawValue ?? "error")")
            throw error
        }
        log("credential \(r.account).\(r.field): \(result.outcome.rawValue) in \(result.app ?? "?")\(result.checked == false ? ", the field was not checked" : "")")
        return result
    }
}
