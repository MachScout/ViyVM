import Foundation
import ViyCore
import ViyProtocol

/// Language, time, free space and other things around an application. The guest does it and remembers how it was; here is only what it
/// can't know: the right time, and waiting for macOS to come back from a restart.
enum ConditionMethods: MethodFile {
    static let acts: [String: Bool] = ["vm.conditions": false, "vm.conditions_set": true]

    @MainActor static func answer(_ request: Request, _ host: VMHost, _ client: String) async throws -> Reply {
        try need(host.guest.parts[.root]?.hello)
        guard request.method == "vm.conditions_set" else {
            return Reply(try await host.guest.call(.root, "conditions.get", JSONValue(encoding: ConditionRequest(now: Date().timeIntervalSince1970)), timeout: 60))
        }
        let change: ConditionChange = try request.params.decode()
        try change.check()
        try need(host.guest.parts[.root]?.hello, for: change)
        return Reply(try JSONValue(encoding: await set(change, host)))
    }

    /// Older tools would only say that they don't know the method.
    static func need(_ hello: Hello?, for change: ConditionChange = .init()) throws {
        guard let hello else { throw GuestConnection.gone }
        func old(_ what: String) -> ViyError { ViyError(.toolsOutdated, "The guest tools of this VM (\(hello.version)) don't know \(what).", hint: "Update them: viy tools update <vm>") }
        guard hello.capabilities.contains(.conditions) else { throw old("conditions") }
        // They would leave it out without a word.
        if change.textCorrections != nil, !hello.capabilities.contains(.textCorrections) { throw old("text corrections") }
    }

    @MainActor private static func set(_ change: ConditionChange, _ host: VMHost) async throws -> ConditionResult {
        // After the clicks and keys that came before.
        var (result, late) = try await host.inOrder {
            let r = try await ask(change, host)
            return (try await AccessibilityPanel.finish(r, of: change, HostDesk(host: host)) { try await state(host) }, !AccessibilityPanel.left(r).isEmpty)
        }
        if change.restart == true, result.state.restartPending == true { try await restart(host); result.restarted = true; late = true }
        guard late else { return result }
        // System Settings and the restart have eaten the first seconds of a moment that was asked for.
        if change.time != nil {
            let again = try await ask(ConditionChange(time: change.time), host)
            result.steps.removeAll { $0.name == .time }; result.steps += again.steps
        }
        result.state = try await state(host)
        return result
    }

    @MainActor private static func state(_ host: VMHost) async throws -> ConditionState {
        (try await host.guest.call(.root, "conditions.get", JSONValue(encoding: ConditionRequest(now: Date().timeIntervalSince1970)), timeout: 60).decode() as ConditionResult).state
    }

    @MainActor private static func ask(_ change: ConditionChange, _ host: VMHost) async throws -> ConditionResult {
        try await host.guest.call(.root, "conditions.set", JSONValue(encoding: ConditionRequest(now: Date().timeIntervalSince1970, change: change)), timeout: 100).decode()
    }

    /// Restarts macOS and waits until the desktop is ready again. The VM itself runs on, so its window and its network rules stay.
    @MainActor private static func restart(_ host: VMHost, within: Double = 240) async throws {
        let old = host.guest.parts
        _ = try await host.guest.call(.root, "conditions.restart", timeout: 25)
        log("restarting macOS for its language")
        let end = ContinuousClock.now + .seconds(within)
        while .now < end {
            let new = host.guest.parts
            // Both parts have to be new: the old ones may still answer while macOS goes down.
            if host.state == .guestReady, [.root, .session].allSatisfy({ new[$0] != nil && new[$0] !== old[$0] }) { return }
            guard !host.state.isOff else { throw ViyError(.vmNotRunning, "The VM was switched off instead of restarted.", hint: "Start it again: its conditions stay.") }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw ViyError(.timeout, "macOS in the VM did not come back in \(Int(within)) seconds after its restart.", hint: "Look at a screenshot: it may wait for a password.")
    }

    /// A clock that was set on purpose is right again after a start of macOS, so the guest puts it where it should be.
    @MainActor static func connected(_ root: GuestConnection) {
        guard root.hello.capabilities.contains(.conditions) else { return }
        Task {
            do {
                let a: ClockAnswer = try await root.call("conditions.clock", JSONValue(encoding: ConditionRequest(now: Date().timeIntervalSince1970))).decode()
                if abs(a.late) > 0.5 { log("the clock that was set in the guest was off by \(String(format: "%.1f", a.late)) s") }
            } catch { log("the guest was not told the right time: \(error)") }
        }
    }
}
