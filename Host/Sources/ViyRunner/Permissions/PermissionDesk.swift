import Foundation
import ViyCore
import ViyProtocol

/// What the steps through System Settings need of a VM; a made-up one in tests.
@MainActor protocol PermissionDesk {
    var source: any WaitSource { get }
    /// Runs a program as the user of the VM.
    func run(_ command: [String]) async throws -> ExecResult
    func input(_ actions: [InputAction]) async throws
    /// Throws when no password is saved for the user of the VM. Types nothing.
    func checkPassword() async throws
    func typePassword(_ ref: String) async throws -> TypeCredentialResult
}

/// The VM of this process, for a job that has its turn: nobody else types or clicks meanwhile.
@MainActor struct HostDesk: PermissionDesk {
    let host: VMHost
    static let request = TypeCredentialRequest(account: "macos", field: "password", submit: true)
    var source: any WaitSource { host }

    func run(_ command: [String]) async throws -> ExecResult {
        try host.mustAct()
        return try await host.guest.call(.root, "exec.run", JSONValue(encoding: ExecRequest(command: command, timeout: 30)), timeout: 38).decode()
    }
    func input(_ actions: [InputAction]) async throws {
        let plan = InputPlan(width: host.width, height: host.height, naturalScrolling: true)
        _ = try await InputRun(plan: plan, source: host) { try await host.press($0) }.run(actions)
    }
    func checkPassword() async throws { _ = try await CredentialMethods.account(Self.request, host) }
    func typePassword(_ ref: String) async throws -> TypeCredentialResult {
        var r = Self.request; r.ref = ref
        return try await CredentialMethods.typeNow(r, CredentialMethods.account(r, host), host)
    }
}
