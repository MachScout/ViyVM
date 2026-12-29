import Foundation
import ViyProtocol

/// One thing of the system besides files: a service, a user, a port. Everything in `facts` is compared.
struct SystemItem: Codable, Equatable, Sendable {
    var id: String
    var facts: [String: String]
    init(_ id: String, _ facts: [String: String?] = [:]) { self.id = id; self.facts = facts.compactMapValues { $0 } }
}

/// Where the parts of the system are read from; a made-up one in tests.
struct SystemSource: Sendable {
    /// Runs a program as root: words and seconds.
    var run: @Sendable ([String], Double) throws -> ExecResult
    var file: @Sendable (String) -> Data? = { FileManager.default.contents(atPath: $0) }
    var list: @Sendable (String) -> [String] = { ((try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? []).sorted() }
    /// The user at the screen.
    var session: (user: String, uid: UInt32)?
    /// Their home folder.
    var home: String? { session.flatMap { getpwuid($0.uid) }.map { String(cString: $0.pointee.pw_dir) } }

    /// What a program prints; everything else is a reason why the area is unknown.
    func output(_ words: String..., seconds: Double = 15, others: Set<Int32> = []) throws -> String {
        let name = (words[0] as NSString).lastPathComponent
        var r = try run(words, seconds)
        // The service behind it may not be ready yet: `dscl` failed with "invalid reference" three seconds after a login of 27.3.1. Asked once more.
        if r.status != 0, !r.timedOut, !others.contains(r.status) { usleep(500_000); r = try run(words, seconds) }
        if r.timedOut { throw Unreadable("\(name) did not answer in \(Int(seconds)) s") }
        guard r.status == 0 || others.contains(r.status) else {
            let why = (r.errors.isEmpty ? r.output : r.errors).split(separator: "\n").last.map { ": \($0.prefix(160))" } ?? ""
            throw Unreadable("\(name) failed with \(r.status)\(why)")
        }
        if r.truncated { throw Unreadable("\(name) wrote too much") }
        return r.output
    }
    func plist(_ path: String) -> [String: Any]? { file(path).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } }
}

/// The reason why nobody can tell.
struct Unreadable: Error { var why: String; init(_ why: String) { self.why = why } }

/// One area: how it is read. What is left out of it, and why, is said where that is done.
struct SystemReader: Sendable {
    var area: SystemArea
    var read: @Sendable (SystemSource) throws -> [SystemItem]

    static let all: [SystemReader] = [
        .init(area: .daemons, read: LaunchServices.daemons), .init(area: .agents, read: LaunchServices.agents),
        .init(area: .backgroundItems) { BackgroundItems.parse(try $0.output("/usr/bin/sfltool", "dumpbtm")) },
        .init(area: .systemExtensions) { SystemLists.systemExtensions(try $0.output("/usr/bin/systemextensionsctl", "list")) },
        .init(area: .kernelExtensions) { SystemLists.kernelExtensions(try $0.output("/usr/bin/kmutil", "showloaded", "--list-only")) },
        .init(area: .networkExtensions, read: NetworkSettings.extensions), .init(area: .network, read: NetworkSettings.services),
        .init(area: .packages, read: SystemLists.packages),
        .init(area: .users) { try Directory.users(try $0.output("/usr/bin/dscl", "-plist", ".", "-readall", "/Users", "UniqueID", "PrimaryGroupID", "NFSHomeDirectory", "UserShell", "RealName", "IsHidden")) },
        .init(area: .groups) { try Directory.groups(try $0.output("/usr/bin/dscl", "-plist", ".", "-readall", "/Groups", "PrimaryGroupID", "GroupMembership")) },
        .init(area: .certificates) { Certificates.list(try $0.output("/usr/bin/security", "find-certificate", "-a", "-Z", "/Library/Keychains/System.keychain")) },
        // It fails when there are none.
        .init(area: .trust) { try Certificates.trust(try $0.run(["/usr/bin/security", "dump-trust-settings", "-d"], 15)) },
        .init(area: .profiles) { try SystemLists.profiles(try $0.output("/usr/bin/profiles", "show", "-all", "-output", "stdout-xml")) },
        .init(area: .permissions, read: Databases.permissions), .init(area: .rights, read: Databases.rights),
        .init(area: .firewall, read: Firewall.read),
        .init(area: .ports) { _ in ListeningPorts.read() },
        .init(area: .protection, read: SystemLists.protection),
    ]
}

/// Sealed by macOS, so nothing there comes from an installer.
func isOfMacOS(_ path: String) -> Bool { ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/bin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) } }

/// `name: value`, `name = value`, with spaces around.
func pair(_ line: Substring, _ mark: String) -> (key: String, value: String)? {
    guard let r = line.range(of: mark) else { return nil }
    return (line[..<r.lowerBound].trimmingCharacters(in: .whitespaces), line[r.upperBound...].trimmingCharacters(in: .whitespaces))
}
