import Foundation
import ViyProtocol

/// Where one version of macOS keeps its permissions and what it calls things. All of it was read on the versions named here;
/// another version needs one more entry and, where it does something in a new way, one more case.
struct SettingsGuide: Sendable {
    /// A list of applications in Privacy & Security.
    struct List: Sendable {
        enum Kind: Sendable {
            /// A switch for each application.
            case switches
            /// An application is in the list or not; "Details" opens a sheet that can take it out.
            case details
        }
        var link: String
        /// Where the link leads only near the list: identifier of the button that opens it, or how it begins.
        var button: String?
        var kind = Kind.switches
        /// What `tccutil` calls it.
        var service: String
    }
    enum Extensions: Sendable {
        /// A sheet with a switch for each extension, for every kind of them. The kind goes to the end of the link.
        case sheet(link: @Sendable (String) -> String)
        /// One button for what was blocked. There is no way back.
        case blocked(link: String)
        static let kindSuffix = ".extension-point"
    }

    var version: Int
    /// Identifier of the window of System Settings.
    var window: String
    var disk, accessibility: List
    var extensions: Extensions
    /// What SecurityAgent says when it asks for the password for this very change, word for word. Without an entry System Settings asks
    /// by itself, and then whatever SecurityAgent shows belongs to somebody else.
    var questions: [PermissionKind: String] = [:]
    /// The section of filters in Network: how its button begins. It is there only while a filter is.
    var filters = ["Filters", "VPN & Filters"]
    static let network = "x-apple.systempreferences:com.apple.Network-Settings.extension"
    /// Buttons that lead on through the sheets, as whole names.
    var onward: Set<String> = ["Later"]

    static let all = [
        SettingsGuide(version: 13, window: "main",
                      disk: .init(link: privacy + "Privacy_AllFiles", service: "SystemPolicyAllFiles"),
                      accessibility: .init(link: privacy + "Privacy_Accessibility", service: "Accessibility"),
                      extensions: .blocked(link: privacy + "Security"),
                      questions: [.networkFilter: modifiesFilter]),
        SettingsGuide(version: 14, window: "main",
                      disk: .init(link: privacy + "Privacy_AllFiles", service: "SystemPolicyAllFiles"),
                      accessibility: .init(link: privacy + "Privacy_Accessibility", service: "Accessibility"),
                      extensions: .blocked(link: privacy + "Security"),
                      questions: [.networkFilter: modifiesFilter]),
        SettingsGuide(version: 15, window: "main",
                      disk: .init(link: privacy + "Privacy_AllFiles", service: "SystemPolicyAllFiles"),
                      accessibility: .init(link: privacy + "Privacy_Accessibility", service: "Accessibility"),
                      extensions: .sheet(link: sheet),
                      questions: [.systemExtension: modifiesExtension, .networkFilter: modifiesFilter]),
        SettingsGuide(version: 26, window: "main",
                      disk: .init(link: privacy + "Privacy_AllFiles", service: "SystemPolicyAllFiles"),
                      accessibility: .init(link: privacy + "Privacy_Accessibility", service: "Accessibility"),
                      extensions: .sheet(link: sheet),
                      questions: [.systemExtension: modifiesExtension, .networkFilter: modifiesFilter]),
        SettingsGuide(version: 27, window: "Main",
                      disk: .init(link: privacy + "Privacy_AllFiles", button: "Full Disk Access_Navigator", service: "SystemPolicyAllFiles"),
                      accessibility: .init(link: privacy + "Privacy_Accessibility", kind: .details, service: "Accessibility"),
                      extensions: .sheet(link: sheet),
                      questions: [.systemExtension: modifiesExtension, .networkFilter: modifiesFilter],
                      // First less than all is offered, then what the application will be able to do is listed, each to be confirmed.
                      onward: ["Later", "Quit Later", "Bypass System Protections", "Override System Protections", "Turn On Full Disk Access", "Allow System & App Protection Override"]),
    ]
    private static let modifiesExtension = "System Extensions is trying to modify a System Extension.", modifiesFilter = "VPN is trying to modify your system settings."
    @Sendable private static func sheet(_ kind: String) -> String { "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=" + kind + Extensions.kindSuffix }
    private static let privacy = "x-apple.systempreferences:com.apple.preference.security?"

    func list(_ p: PermissionKind) -> List { p == .accessibility ? accessibility : disk }

    static func of(_ os: String?, _ p: PermissionKind) throws -> SettingsGuide {
        if let g = all.first(where: { os?.split(separator: ".").first == "\($0.version)" }) { return g }
        throw ViyError(.badRequest, "How to change \(p.words) is known for macOS \(all.map { "\($0.version)" }.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))), and this VM has \(os ?? "an unknown version"). Nothing was done.",
                       hint: "Go through System Settings with vm_input or viy input.")
    }
}
