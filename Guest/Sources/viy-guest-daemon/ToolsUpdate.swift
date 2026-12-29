import Foundation
import ViyGuestCore
import Security
import ViyProtocol

/// Replaces the guest tools by a package from the host. Everything that runs as root from it is inside the
/// application's signature, and only a signature of the team that signed this daemon is accepted.
enum ToolsUpdate {
    private static let label = "com.machscout.viyvm.guest-update"
    static let logFile = "/var/log/com.machscout.viyvm.guest-update.log"

    static func run(_ r: TransferRequest) throws -> JSONValue {
        let folder = "/var/db/\(label)"
        try? FileManager.default.removeItem(atPath: folder)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let app = folder + "/ViyGuestTools.app"
        do {
            _ = try Files.perform(TransferRequest(token: r.token, receive: true, path: app, replace: false))
            try PackageCheck.verify(URL(fileURLWithPath: app), team: PackageCheck.ownTeam())
        } catch { try? FileManager.default.removeItem(atPath: folder); throw error }

        // A job of its own: the installer ends this daemon, and launchd ends everything the daemon started.
        let job: [String: Any] = ["Label": label, "RunAtLoad": true, "ProgramArguments": ["/bin/bash", app + "/Contents/Resources/install.sh"],
                                  "StandardOutPath": logFile, "StandardErrorPath": logFile]
        let plist = folder + "/\(label).plist"
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: URL(fileURLWithPath: plist))
        try? FileManager.default.removeItem(atPath: logFile)
        _ = try? CommandRunner.run(["/bin/launchctl", "bootout", "system/\(label)"], timeout: 10)
        let started = try CommandRunner.run(["/bin/launchctl", "bootstrap", "system", plist], timeout: 10)
        guard started.status == 0 else { throw ViyError(.internalError, "The installer did not start: \(started.errors.prefix(200))") }
        return .object([:])
    }
}
