import Foundation
import ViyCore
import ViyProtocol

/// What an update needs of a VM besides System Settings; a made-up one in tests.
@MainActor protocol UpdateDesk: PermissionDesk {
    /// What the two parts of the guest tools said when they connected; nil while they are not there.
    var rootHello: Hello? { get }
    var sessionHello: Hello? { get }
    /// Runs a program as root, outside of the user's session.
    func asRoot(_ command: [String], timeout: Double) async throws -> ExecResult
    /// Nobody else types or clicks during the job.
    func inTurn(_ job: @escaping @MainActor () async throws -> Void) async throws
    /// Whether the login window waits for a password.
    func waitsForLogin() async -> Bool
    /// Types the password of the user there.
    func logIn() async throws
    /// Bytes that are free on the Mac's disk where the VM is; nil when nobody can tell.
    var macSpace: Int64? { get }
}

extension HostDesk: UpdateDesk {
    var rootHello: Hello? { host.guest.parts[.root]?.hello }
    var sessionHello: Hello? { host.guest.parts[.session]?.hello }

    func asRoot(_ command: [String], timeout: Double) async throws -> ExecResult {
        let (method, params, patience) = try CommandMethods.plan(ExecRequest(command: command, timeout: timeout, root: true), rootHello)
        return try await host.guest.call(.root, method, params, timeout: patience).decode()
    }
    func inTurn(_ job: @escaping @MainActor () async throws -> Void) async throws { try await host.inOrder(job) }
    func waitsForLogin() async -> Bool {
        guard sessionHello == nil, let f = try? await host.focus(nil) else { return false }
        return f.loginScreen && f.secureInput
    }
    func logIn() async throws { _ = try await CredentialMethods.typeNow(Self.request, CredentialMethods.account(Self.request, host), host) }
    var macSpace: Int64? { Home.freeSpace(host.bundle.url).map(Int64.init) }
}
