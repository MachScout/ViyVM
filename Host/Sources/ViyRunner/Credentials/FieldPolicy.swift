import ViyCore
import ViyProtocol

/// Whether somebody looks at the field before a value goes into it.
enum FieldCheck {
    case on
    /// The owner does not want it.
    case off
    /// The VM has no guest tools, so nobody can tell where the focus is.
    case impossible

    /// Guest tools that are only silent now, as during a start, are no reason to type blind.
    init(wanted: Bool, connected: Bool, meta: VMMeta) {
        self = if !connected, !meta.hasTools { .impossible } else { wanted ? .on : .off }
    }
    @MainActor init(_ host: VMHost) { self.init(wanted: host.checksFields, connected: !host.guest.parts.isEmpty, meta: host.bundle.meta) }

    /// Throws when nobody can look and the account does not allow that. A login and a one-time code may be seen.
    func allow(_ r: TypeCredentialRequest, _ account: Credential) throws {
        guard self == .impossible else { return }
        // Also a login: whoever says where it may go means all of the account.
        guard account.binding.isEmpty else {
            throw ViyError(.wrongPlace, "The account \"\(r.account)\" is only for some applications or sites, and this VM has no guest tools that could tell where the focus is. Nothing was typed.", hint: "A person can type it from the window of the VM.")
        }
        // A field that may be visible somewhere is still not one that may go anywhere.
        guard Credential.isSecret(r.field), !account.allowUnchecked else { return }
        throw ViyError(.notSecureField, "This VM has no guest tools, so ViyVM can't see whether a password field has the focus. Nothing was typed.",
                       hint: "A person can type it from the window of the VM, or allow it for this account: viy credentials set <account> --allow-unchecked")
    }
}

/// Which value may go into which field. When in doubt nothing is typed.
enum FieldPolicy {
    private static let system: Set<String> = ["com.apple.loginwindow", "com.apple.SecurityAgent"]

    /// Throws when the value must not be typed. `ref` tells that the client named an element.
    static func check(_ f: FocusInfo, field: String, allowVisible: Bool, ref: Bool = false) throws {
        if ref, f.onRef != true { throw ViyError(.noEditableField, "The element did not take the focus. Nothing was typed.", hint: "Click it first, then call again without ref.") }
        // The lock screen and password prompts of macOS don't always tell their field.
        let byName = f.secureInput && f.secureOwner?.bundleID.map(system.contains) == true
        let unknown = f.field == nil || (byName && f.field?.editable != true)
        let place = f.field.map { "The focus is in \($0.role)\($0.name.map { " \"\($0)\"" } ?? "") of \(f.app?.name ?? "?")" } ?? "The focus is in \(f.app?.name ?? "no application")"

        guard Credential.isSecret(field), !allowVisible else {
            if f.accessibility, !unknown || !byName, f.field?.editable != true, !allowVisible { throw ViyError(.noEditableField, "\(place), which can't be typed into. Nothing was typed.", hint: "Focus a text field first.") }
            return
        }
        let why: String? =
            if !f.secureInput { "no password field is active" }
            else if f.accessibility, !unknown { f.field?.secure == true ? nil : "that is not a password field" }
            else if f.accessibility { byName ? nil : "it does not tell which field has the focus" }
            else if byName || f.loginScreen || f.secureOwner?.pid == f.app?.pid { nil }
            else { "the password field belongs to \(f.secureOwner?.name ?? "another application")" }
        if let why {
            throw ViyError(.notSecureField, "\(place); \(why). Nothing was typed.",
                           hint: "Focus a password field first. A person can allow ordinary fields for \"\(field)\" alone: viy credentials set <account> --visible-field \(field)")
        }
    }
}
