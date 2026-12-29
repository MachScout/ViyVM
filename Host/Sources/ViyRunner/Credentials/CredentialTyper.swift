import Foundation
import ViyCore
import ViyProtocol

/// Types a value key by key and asks before every key whether the focus is still where it was.
@MainActor struct CredentialTyper {
    /// `page`: also from where the page comes.
    var focus: (_ ref: String?, _ page: Bool) async throws -> FocusInfo
    var press: ([InputStep]) async throws -> Void
    /// The layout of the VM. Asked for when the field has the focus: macOS may choose another one for a password field.
    var keyboard: () async -> Keyboard
    /// Gives an element the focus. Nil where nobody can.
    var enter: ((_ ref: String) async throws -> Void)?
    /// A password field turns on secure input a moment after it got the focus.
    var patience = Duration.seconds(1.5)
    var loginPause = Duration.seconds(2)
    /// How long a field may be without an answer that it still has the focus, before the typing ends. No key is pressed meanwhile.
    var returning = Duration.seconds(1)
    static let afterSelecting = 250
    /// Only used for its keys, never for the position of anything.
    private static let plan = InputPlan(width: 1, height: 1, naturalScrolling: true)

    init(focus: @escaping (_ ref: String?, _ page: Bool) async throws -> FocusInfo, press: @escaping ([InputStep]) async throws -> Void, keyboard: @escaping () async -> Keyboard = { .us }, enter: ((String) async throws -> Void)? = nil) {
        self.focus = focus; self.press = press; self.keyboard = keyboard; self.enter = enter
    }

    /// Waits until the field takes a value of this kind, and throws when it is the wrong field or the wrong place.
    /// `pause`: keys come next, so the login screen gets its moment, and a field without secure input is entered again. Without it no key is pressed.
    func ready(_ r: TypeCredentialRequest, _ account: Credential, pause: Bool) async throws -> FocusInfo {
        let visible = account.maySee(r.field)
        var first = try await focus(r.ref, true)
        // For a login in a password field too: turning it on counts as a move of the focus.
        func isLate() -> Bool { !first.secureInput && (first.field?.secure ?? (!first.accessibility && !visible && Credential.isSecret(r.field))) }
        func wait() async throws {
            let end = ContinuousClock.now + patience
            while isLate(), .now < end {
                try await Task.sleep(for: .milliseconds(50))
                first = try await focus(r.ref, true)
            }
        }
        try await wait()
        // Safari of macOS 13.6 sometimes gives a field in a new page the focus and never turns secure input on, about once in five runs of the
        // checks. To focus it again or to click it changes nothing, to leave it and come back does. Only for a field that was named.
        if isLate(), first.onRef == true, first.field?.secure == true, let ref = r.ref, let enter {
            // Not where the account may not go, and not before the owner was asked: what follows is a key in that page.
            try account.binding.check(AccountPlace(first), account: r.account)
            guard pause else {
                // Whether it can be entered shows when the keys come, and then it is checked again.
                var seen = first; seen.secureInput = true; seen.secureOwner = first.app
                try FieldPolicy.check(seen, field: r.field, allowVisible: visible, ref: true)
                return first
            }
            log("the field has the focus without secure input, so it is left and entered again")
            try await press(Self.plan.steps([.key("tab")]))
            // A key that a busy application takes later would lead away from the field again.
            let end = ContinuousClock.now + returning
            while first.onRef == true, .now < end { try await Task.sleep(for: .milliseconds(50)); first = try await focus(r.ref, false) }
            try await enter(ref)
            first = try await focus(r.ref, true)
            try await wait()
            log("secure input: \(first.secureOwner?.name ?? "off")")
        }
        // The login screen turns it on before its field takes keys, and a password without its first letters is a wrong one.
        if pause, first.loginScreen, first.secureInput {
            let ready = ContinuousClock.now + loginPause
            while .now < ready { try await Task.sleep(for: .milliseconds(100)) }
            first = try await focus(r.ref, true)
        }
        try FieldPolicy.check(first, field: r.field, allowVisible: visible, ref: r.ref != nil)
        try account.binding.check(AccountPlace(first), account: r.account)
        return first
    }

    /// `allowed` is the place that a person has said yes to.
    func type(_ value: Secret, _ r: TypeCredentialRequest, _ account: Credential, allowed: AccountPlace? = nil) async throws -> TypeCredentialResult {
        let first = try await ready(r, account, pause: true)
        if let allowed, !allowed.isSame(AccountPlace(first)) {
            throw ViyError(.wrongPlace, "The user allowed it for one field in \(allowed.words). Since then the focus has moved, and now it is in \(AccountPlace(first).words). Nothing was typed.", hint: "Go to the field and call again.")
        }
        let plan = try await plan(r), keys = try keys(value, r, plan)
        var out = TypeCredentialResult(outcome: .typed, app: first.app?.name, name: first.field?.name, secure: first.field?.secure ?? first.secureInput, submitted: false)

        // No answer counts as moved: typing blind is what must not happen.
        let token = first.token
        func stays() async -> Bool {
            var end: ContinuousClock.Instant?
            while true {
                let now = try? await focus(nil, false)
                if now?.token == token { return true }
                // Counted from the first other answer: a busy application may need longer than that only to stay silent once.
                end = end ?? .now + returning
                guard .now < end!, (try? await Task.sleep(for: .milliseconds(50))) != nil else {
                    log("the focus moved from \(first.field?.role ?? "?") in \(first.app?.name ?? "?") to \(now?.field?.role ?? "an unknown field") in \(now?.app?.name ?? "?"), secure input: \(now?.secureOwner?.name ?? "off")")
                    return false
                }
            }
        }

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
        let plan = try await plan(r), keys = try keys(value, r, plan)
        try await press(plan.steps([.key("cmd+a"), .wait(ms: Self.afterSelecting)]))
        for key in keys { try await press(key) }
        if r.submit == true { try await press(plan.steps([.key("return")])) }
        return TypeCredentialResult(outcome: .typed, secure: false, submitted: r.submit == true, checked: false)
    }

    /// A password typed with the keys of a guessed layout is a wrong one, and nobody sees it.
    func plan(_ r: TypeCredentialRequest) async throws -> InputPlan {
        var plan = Self.plan
        for _ in 0..<3 {
            plan.keyboard = await keyboard()
            if !plan.keyboard.unread { return plan }
        }
        throw ViyError(.timeout, "The guest tools did not tell the keyboard layout of the VM, so \(r.account).\(r.field) was not typed.", hint: "The VM may be busy. Try again in a moment.")
    }

    /// Key by key, for the focus is looked at before each. Checked before the first one. Which character it is would already tell something about the value.
    func keys(_ value: Secret, _ r: TypeCredentialRequest, _ plan: InputPlan) throws -> [[InputStep]] {
        try value.reveal().flatMap { c in
            guard let strokes = plan.strokes(c), c != "\n", c != "\t" else {
                throw ViyError(.unmappedCharacter, "\(r.account).\(r.field) can't be typed on \(plan.keyboard.words). Nothing was typed.")
            }
            return strokes
        }
    }
}

enum CredentialMethods {
    /// The place that a person has allowed for this request, when they were asked.
    @TaskLocal static var allowed: AccountPlace?

    @MainActor static func type(_ params: JSONValue, _ host: VMHost) async throws -> JSONValue {
        let r: TypeCredentialRequest = try params.decode(), account = try await account(r, host)
        var place = allowed
        if account.confirm {
            let seen = if let place { place } else { try await look(r, host) }
            try await confirm(r, seen, host); place = seen
        }
        return try await host.inOrder { [place] in try await JSONValue(encoding: typeNow(r, account, host, check: FieldCheck(host), allowed: place)) }
    }

    /// Finds everything that would refuse it before a person is asked, and says where it would go. It gives the field the focus, and types nothing.
    @MainActor static func look(_ r: TypeCredentialRequest, _ host: VMHost) async throws -> AccountPlace {
        let account = try await account(r, host)
        return try await host.inOrder { try await lookNow(r, account, host, check: FieldCheck(host)) }
    }
    /// For a job that has its turn already.
    @MainActor private static func lookNow(_ r: TypeCredentialRequest, _ account: Credential, _ host: VMHost, check: FieldCheck) async throws -> AccountPlace {
        try host.mustAct()
        try check.allow(r, account)
        let typer = typer(host)
        func canBeTyped() async throws { _ = try await typer.keys(account.text(r.field, account: r.account), r, typer.plan(r)) }
        guard check == .on else { try await canBeTyped(); return AccountPlace() }
        if let ref = r.ref { try await focus(ref, host) }
        let place = try await AccountPlace(typer.ready(r, account, pause: false))
        try await canBeTyped()
        return place
    }

    /// For an account whose owner confirms each time. Off the main actor, and the client is told that somebody is still at work.
    @MainActor private static func confirm(_ r: TypeCredentialRequest, _ place: AccountPlace, _ host: VMHost) async throws {
        let ping = ClientServer.ping, name = host.bundle.name
        log("asking the person to confirm the account \(r.account)")
        let pinging = Task { while !Task.isCancelled { _ = ping(); try? await Task.sleep(for: .seconds(1)) } }
        defer { pinging.cancel() }
        try await Task.detached { try Approval.typing(r.account, vm: name, place) }.value
    }

    /// What the person chose in the window. An agent's wait may still hold the turn; when it ends, the person may have given control back,
    /// and the agent may have moved the focus into a field of its own.
    @MainActor static func typeForPerson(_ r: TypeCredentialRequest, _ host: VMHost) async throws {
        let period = host.control.period, check = FieldCheck(host), first = check == .on ? try await host.focus(nil, page: true) : nil, account = try await account(r, host)
        if account.confirm { try await confirm(r, first.map(AccountPlace.init) ?? AccountPlace(), host) }
        try await host.inOrder {
            let stays = check == .on ? try await host.focus(nil).token == first?.token : true
            guard stays, host.control.holds(since: period) else {
                throw ViyError(.notSecureField, "Control was given back or the focus moved before the text could be typed. Nothing was typed.", hint: "Take control, click the field and choose the account again.")
            }
            _ = try await Control.$trusted.withValue(true) { try await typeNow(r, account, host, check: check == .impossible ? .off : check) }
        }
    }

    /// An account that its owner confirms is typed only into the field that they were asked about.
    @MainActor static func agreed<T>(_ account: Credential, look: () async throws -> AccountPlace, ask: (AccountPlace) async throws -> Void, type: (AccountPlace?) async throws -> T) async throws -> T {
        guard account.confirm else { return try await type(nil) }
        let place = try await look()
        try await ask(place)
        return try await type(place)
    }

    /// The password of the VM's user for a job of ViyVM itself, such as a permission, which has its turn already.
    @MainActor static func typeOwn(_ r: TypeCredentialRequest, _ host: VMHost) async throws -> TypeCredentialResult {
        let account = try await account(r, host)
        return try await agreed(account, look: { try await lookNow(r, account, host, check: .on) }, ask: { try await confirm(r, $0, host) }) { try await typeNow(r, account, host, allowed: $0) }
    }

    /// Throws when there is no such account or field.
    @MainActor static func account(_ r: TypeCredentialRequest, _ host: VMHost) async throws -> Credential {
        // Off the main actor: a locked Keychain takes its time.
        let (store, name, meta) = (host.credentials, host.bundle.name, host.bundle.meta)
        let account = try await Task.detached { try store.resolve(r.account, vm: name, meta: meta) }.value
        _ = try account.text(r.field, account: r.account)
        return account
    }

    @MainActor private static func focus(_ ref: String, _ host: VMHost) async throws {
        let _: ElementActionResult = try await host.guest.call(.session, "element.act", JSONValue(encoding: ElementActionRequest(ref: ref, action: .focus)), timeout: 10).decode()
    }
    @MainActor private static func typer(_ host: VMHost) -> CredentialTyper { CredentialTyper(focus: { try await host.focus($0, page: $1) }, press: { try await host.press($0) }, keyboard: { await host.keyboard() }, enter: { try await focus($0, host) }) }

    /// For a job that has its turn already. Those of ViyVM itself, such as permissions, always check the field.
    @MainActor private static func typeNow(_ r: TypeCredentialRequest, _ account: Credential, _ host: VMHost, check: FieldCheck = .on, allowed: AccountPlace? = nil) async throws -> TypeCredentialResult {
        // Focusing is an action too, and a person may have taken control while this waited for its turn.
        try host.mustAct()
        try check.allow(r, account)
        if let ref = r.ref { await HitLog.current?.ref(ref, host); try await focus(ref, host) } else { await HitLog.current?.focus(1, host) }
        if r.field == Credential.totp, let code = try? TOTP(account.fields[r.field]!) {
            // A code that ends while it is typed would be refused.
            let left = code.remaining(at: Date())
            if left < 3 { try await Task.sleep(for: .seconds(left + 0.1)) }
        }
        let value = try account.text(r.field, account: r.account)
        // Known from here on, so that no answer gives it away, not even while it is typed.
        host.redactor.add(value, account: r.account, field: r.field)
        let typer = typer(host), result: TypeCredentialResult
        do { result = try await check == .on ? typer.type(value, r, account, allowed: allowed) : typer.typeUnchecked(value, r) } catch {
            log("credential \(r.account).\(r.field): refused, \((error as? ViyError)?.code.rawValue ?? "error")")
            throw error
        }
        log("credential \(r.account).\(r.field): \(result.outcome.rawValue) in \(result.app ?? "?")\(result.checked == false ? ", the field was not checked" : "")")
        return result
    }
}
