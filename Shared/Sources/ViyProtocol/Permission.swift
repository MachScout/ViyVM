import Foundation

/// What only a person can allow, in System Settings.
public enum PermissionKind: String, Codable, Sendable, CaseIterable {
    case fullDiskAccess = "full_disk_access"
    /// To control the Mac and other applications. On macOS 27 this is "System & App Protection Override".
    case accessibility
    case systemExtension = "system_extension"
    /// The question whether an application may filter the network; its extension has to run before.
    case networkFilter = "network_filter"

    /// As System Settings calls it.
    public var words: String {
        switch self {
        case .fullDiskAccess: "Full Disk Access"
        case .accessibility: "Accessibility"
        case .systemExtension: "System extension"
        case .networkFilter: "Network filter"
        }
    }
}

public struct PermissionRequest: Codable, Equatable, Sendable {
    public var permission: PermissionKind
    /// Bundle identifier of the application, or of a system extension; or `guestTools`.
    public var app: String
    /// Take it away instead.
    public var revoke: Bool?
    public init(permission: PermissionKind, app: String, revoke: Bool? = nil) { self.permission = permission; self.app = app; self.revoke = revoke }

    /// Short for the identifier of ViyGuestTools.app. Its `full_disk_access` also covers the commands of `viy exec` and copies.
    public static let guestTools = "guest-tools"

    /// Seconds a client has to wait for the answer. System Settings alone once took 44 s to open, and the runner gives up before.
    public static let patience = 330.0
    public static let limit = 300.0
    /// Versions of macOS whose System Settings are known, each after a full live check.
    public static let systems = [13, 14, 15, 26, 27]
}

public struct PermissionResult: Codable, Equatable, Sendable {
    public var permission: PermissionKind
    /// Its name as System Settings shows it.
    public var name: String
    /// How it is now, read anew after the last step.
    public var granted: Bool
    /// False when it was so already.
    public var changed: Bool
    /// What macOS calls it, for example `activated enabled`.
    public var state: String
    public var steps: [String]
    public var seconds: Double
    public init(permission: PermissionKind, name: String, granted: Bool, changed: Bool, state: String, steps: [String], seconds: Double) {
        self.permission = permission; self.name = name; self.granted = granted; self.changed = changed; self.state = state; self.steps = steps; self.seconds = seconds
    }

    public var lines: [String] {
        [(changed ? "" : "Nothing to do: ") + "\(permission.words) of \(name) is \(granted ? "on" : "off") (\(state))"]
            + (changed ? ["steps: " + steps.joined(separator: " → ") + String(format: "; %.0f s", seconds)] : [])
    }
}

extension ViyError.Code {
    /// The way through System Settings did not lead to the end; the message tells how far it came.
    public static let permissionNotChanged = Self(rawValue: "permission_not_changed")
    /// Another call goes through System Settings now; what would disturb it is refused.
    public static let permissionRunning = Self(rawValue: "permission_running")
    /// macOS has nothing to allow yet: the application has to ask first.
    public static let permissionNotAsked = Self(rawValue: "permission_not_asked")
    /// macOS asks on the screen whether the guest tools may do this, and nobody has answered.
    public static let consentNeeded = Self(rawValue: "consent_needed")
}
