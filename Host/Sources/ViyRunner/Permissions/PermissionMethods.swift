import Foundation
import ViyCore
import ViyProtocol

/// `vm.permission`: what only a person can allow in System Settings.
@MainActor enum PermissionMethods {
    /// What the call that is under way is about. A process runs one VM.
    static var running: String?
    /// These need the screen or the guest tools to themselves. Commands, copies and everything that only reads may go on.
    static let disturbing: Set = ["vm.input", "vm.element_action", "vm.type_credential", "vm.permission", "vm.update_tools", "vm.apply_settings", "vm.request_accessibility", "vm.conditions_set", "vm.update_install"]

    /// Waiting for its turn, a click would outlive the patience of its client and be done minutes later on another screen.
    static func refuse(_ method: String) throws {
        guard let running, disturbing.contains(method) else { return }
        throw ViyError(.permissionRunning, "A permission is being changed in System Settings now: \(running). Nothing was done.", hint: "It takes up to \(Int(PermissionRequest.limit / 60)) minutes. Looking at the screen is possible meanwhile; act after it has ended.")
    }

    static func change(_ params: JSONValue, _ host: VMHost) async throws -> JSONValue {
        let r: PermissionRequest
        do { r = try params.decode() } catch is DecodingError {
            throw ViyError(.badRequest, "Give permission and app.", hint: "Permissions: \(PermissionKind.allCases.map(\.rawValue).joined(separator: ", ")). app is a bundle identifier.")
        }
        guard let session = host.guest.parts[.session] else { throw GuestConnection.gone }
        try GuestPart(session.hello).needIdentifiers()
        // Not one after the other: the second would find a screen that its client has never seen.
        try refuse("vm.permission")
        running = "\(r.permission.words) of \(r.app)"
        defer { running = nil }
        // The whole way has one turn: a click of somebody else in between would lead elsewhere.
        return try await host.inOrder { try await JSONValue(encoding: change(r, os: session.hello.os, HostDesk(host: host))) }
    }

    static func change(_ r: PermissionRequest, os: String?, _ desk: any PermissionDesk, pace: Double = 1) async throws -> PermissionResult {
        let on = r.revoke != true, began = ContinuousClock.now
        let run = SettingsRun(desk, try SettingsGuide.of(os, r.permission), r.permission, on: on, pace: pace)
        do {
            let app = try await PermissionSubject.find(r.app, run), outcome: (granted: Bool, state: String), before: Int
            run.app = app.app
            if r.permission == .networkFilter {
                before = 0
                outcome = try await FilterApproval(run: run, app: app).change()
            } else {
                try await run.clearTheWay()
                before = run.steps.count
                outcome = try await r.permission == .systemExtension ? ExtensionApproval(run: run, app: app).change() : PrivacyList(run: run, permission: r.permission, app: app).change()
            }
            guard outcome.granted == on else { throw run.failed("\(r.permission.words) of \(app.name) is \(outcome.granted ? "on" : "off") at the end (\(outcome.state)).") }
            let seconds = (began.duration(to: .now) / .seconds(1) * 10).rounded() / 10
            return PermissionResult(permission: r.permission, name: app.name, granted: on, changed: run.steps.count > before, state: outcome.state, steps: run.steps, seconds: seconds)
        } catch var e as ViyError {
            // Nothing was touched yet, or a person has taken over: the error says it all.
            guard !run.steps.isEmpty || e.code == .permissionNotChanged, e.code != .personInControl else { throw e }
            e.message += "\nDone so far: \(run.steps.isEmpty ? "nothing" : run.steps.joined(separator: " → ")).\nOn the screen: \(await run.screen())"
            throw e
        }
    }
}
