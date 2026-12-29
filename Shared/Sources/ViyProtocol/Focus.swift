import Foundation

/// Where typed text would go, as far as the guest can tell. Never says what the field contains.
public struct FocusInfo: Codable, Equatable, Sendable {
    public struct Field: Codable, Equatable, Sendable {
        /// As in `ElementInfo`, without "AX".
        public var role: String
        public var name: String?
        public var editable: Bool
        /// A password field.
        public var secure: Bool
        public init(role: String, name: String? = nil, editable: Bool, secure: Bool) { self.role = role; self.name = name; self.editable = editable; self.secure = secure }
    }
    /// Without the permission `field` is never there.
    public var accessibility: Bool
    /// Nobody is logged in; `viy-guest-daemon` answers then.
    public var loginScreen: Bool
    public var app: AppInfo?
    /// Secure keyboard entry, which password fields turn on, and who holds it.
    public var secureInput: Bool
    public var secureOwner: AppInfo?
    public var field: Field?
    /// Another one as soon as the focus is somewhere else.
    public var token: String
    /// Whether the focus is on the element that was asked about.
    public var onRef: Bool?
    /// From where the web page with the field comes, as `WebOrigin` tells it. Of a frame in a page it is that of the frame, for the frame reads what is typed.
    /// Only when it was asked for. Empty when there is a page, or may be one, and its address can't be read; nil when there is none.
    /// Older guest tools never tell it.
    public var page: String?
    public init(accessibility: Bool, loginScreen: Bool = false, app: AppInfo? = nil, secureOwner: AppInfo? = nil, field: Field? = nil, token: String, onRef: Bool? = nil, page: String? = nil) {
        self.accessibility = accessibility; self.loginScreen = loginScreen; self.app = app; self.secureInput = secureOwner != nil; self.secureOwner = secureOwner
        self.field = field; self.token = token; self.onRef = onRef; self.page = page
    }
}

public struct FocusRequest: Codable, Sendable {
    public var ref: String?
    /// Also from where the page comes. That takes a look at everything around the field, too much before each key.
    public var page: Bool?
    public init(ref: String? = nil, page: Bool? = nil) { self.ref = ref; self.page = page }
}

public struct TypeCredentialRequest: Codable, Sendable {
    /// Name of the account; `macos` is the user of the VM.
    public var account: String
    public var field: String
    /// Element that gets the focus first. Without it the value goes where the focus is.
    public var ref: String?
    /// Press Return at the end.
    public var submit: Bool?
    public init(account: String, field: String, ref: String? = nil, submit: Bool? = nil) { self.account = account; self.field = field; self.ref = ref; self.submit = submit }
}

public struct TypeCredentialResult: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case typed
        /// The focus moved while typing; a part of the value is in the first field.
        case interrupted
    }
    public var outcome: Outcome
    public var app: String?
    public var name: String?
    /// Went into a password field, as far as known.
    public var secure: Bool
    /// Return was pressed.
    public var submitted: Bool
    /// False when nobody looked at the field: there are no guest tools, or the check is switched off.
    public var checked: Bool?
    public init(outcome: Outcome, app: String? = nil, name: String? = nil, secure: Bool, submitted: Bool, checked: Bool? = nil) {
        self.outcome = outcome; self.app = app; self.name = name; self.secure = secure; self.submitted = submitted; self.checked = checked
    }
}
