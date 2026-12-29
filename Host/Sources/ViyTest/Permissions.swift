import Foundation
import Testing
import ViyProtocol

/// A permission that only a person can give, in System Settings.
public enum Permission: Sendable {
    /// On macOS 27 without the choice of single folders.
    case fullDiskAccess
    /// To control the Mac and other applications. On macOS 27 this is "System & App Protection Override".
    case accessibility
    /// For the extensions of the application, after it has asked for them. macOS 13 and 14 have no way to take it back.
    case systemExtension
    /// The answer to the question whether the application may filter the network. Its extension has to run before.
    case networkFilter

    var kind: PermissionKind {
        switch self {
        case .fullDiskAccess: .fullDiskAccess
        case .accessibility: .accessibility
        case .systemExtension: .systemExtension
        case .networkFilter: .networkFilter
        }
    }
}

extension VM {
    /// Gives the application a permission, the way a person does in this version of macOS, with the password of the VM's user (`macos` in the credentials).
    /// An application that runs already may get it only at its next start.
    public func grant(_ permission: Permission, to bundleID: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await self.change(permission, bundleID, on: true) }
    }
    /// Takes it away. An application that runs may keep it until it ends.
    public func revoke(_ permission: Permission, from bundleID: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await located(sourceLocation) { try await self.change(permission, bundleID, on: false) }
    }

    /// The runner of the VM knows the way, the same as for `viy grant`.
    private func change(_ p: Permission, _ id: String, on: Bool) async throws {
        let known = PermissionRequest.systems
        guard known.contains(os.major) else {
            throw VMTestError(message: "ViyTest does not know how to \(on ? "grant" : "revoke") \(p.kind.words) on macOS \(os): the way was checked only on \(known.dropLast().map { "\($0)" }.joined(separator: ", ")) and \(known.last!).")
        }
        await mark()
        _ = try await runner.call("vm.permission", PermissionRequest(permission: p.kind, app: id, revoke: on ? nil : true), timeout: PermissionRequest.patience)
    }
}
