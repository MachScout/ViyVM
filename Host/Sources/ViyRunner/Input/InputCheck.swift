import Foundation
import ViyProtocol

/// Whether the mouse reaches macOS in the VM. A service of macOS takes it and the keyboard there, AppleVirtualPlatformHIDBridge. Now and then, in about 1 of 60
/// starts of 13.6, its link to the window server broke while it was made: the keyboard was there, but no mouse, for good. Clicks were sent and none arrived.
/// Started anew, the service makes both.
@MainActor struct InputCheck {
    /// Lost with the reason why the service could not be started anew, or nil when it was and that did not help.
    enum Answer: Equatable { case arrives, repaired, lost(String?), unknown }

    let session: GuestConnection, guest: GuestHub
    /// How often the pointer is moved until it counts as standing still, 0.1 s each.
    var tries = 50
    /// Moves the pointer; throws while a person controls the VM.
    let move: (Double, Double) async throws -> Void

    /// Killed, and launchd starts it again: System Integrity Protection refuses `launchctl kickstart -k` for services of macOS, seen on 14.6.1 to 27.4.
    /// What launchd started less than ten seconds ago it leaves off for a while, unless it is told to start it.
    nonisolated static let restart = ["/bin/sh", "-c", "/usr/bin/pkill -9 -f '^/usr/libexec/AppleVirtualPlatformHIDBridge'; /bin/launchctl kickstart system/com.apple.Virtualization.AppleVirtualPlatformHIDBridge"]

    func run() async -> Answer {
        guard let arrives = await follows() else { return .unknown }
        if arrives { return .arrives }
        let refused = await startAnew()
        guard let helped = await follows() else { return .unknown }
        return helped ? .repaired : .lost(refused)
    }

    private func startAnew() async -> String? {
        await guest.wait(for: .root)
        do {
            let r: ExecResult = try await guest.call(.root, "exec.run", JSONValue(encoding: ExecRequest(command: Self.restart, timeout: 10, root: true)), timeout: 15).decode()
            return r.status == 0 ? nil : r.errors.isEmpty ? "code \(r.status)" : r.errors.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch { return (error as? ViyError)?.message ?? "\(error)" }
    }

    /// Moves the pointer by a few points and back, and sees whether it moves at all. Nil when nobody can tell where it is, as with older guest tools.
    private func follows() async -> Bool? {
        guard let began = await place() else { return nil }
        for n in 0..<tries {
            // Never twice to the same place: such a move is not sent on, also when the one before it was lost.
            let by = Double(n % 5 + 1) * 4
            do { try await move(began.x + (began.x < 30 ? by : -by), began.y) } catch { return nil }
            for _ in 0..<5 {
                try? await Task.sleep(for: .milliseconds(20))
                guard let now = await place() else { return nil }
                if now != began { try? await move(began.x, began.y); return true }
            }
        }
        return false
    }

    private func place() async -> PointerPlace? { try? await session.call("pointer.get", timeout: 3).decode() }
}
