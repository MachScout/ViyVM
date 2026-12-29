import Foundation
import Synchronization

/// One test has the machine at a time, and there is one machine at a time. Tests of the suite whose machine runs go first;
/// when none of them waits, the machine makes room for another suite.
actor Stage {
    static let shared = Stage()

    /// Stands for the tests that share a machine.
    final class Share: Sendable {
        let spec: MachineSpec
        /// Up until the first failure.
        let firstFailure = Flag(true)
        /// What the test in turn threw that is not of this library.
        let thrown = Mutex<(any Error)?>(nil)
        init(_ spec: MachineSpec) { self.spec = spec }
    }

    private struct Waiting { var id: UUID, share: Share, go: CheckedContinuation<Void, any Error> }
    private var busy = false
    private var line: [Waiting] = []
    /// Changed only by whoever has the turn.
    private var live: (share: Share, machine: Machine)?

    private func enter(_ share: Share) async throws {
        try Task.checkCancellation()
        if !busy { busy = true; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { line.append(Waiting(id: id, share: share, go: $0)) }
        } onCancel: { Task { await self.giveUp(id) } }
    }
    private func giveUp(_ id: UUID) {
        if let i = line.firstIndex(where: { $0.id == id }) { line.remove(at: i).go.resume(throwing: CancellationError()) }
    }
    private func leave() {
        guard !line.isEmpty else { busy = false; return }
        line.remove(at: line.firstIndex { $0.share === live?.share } ?? 0).go.resume()
    }

    /// Runs a test when it is its turn. `body` gets the machine, and says what becomes of it.
    func turn(_ share: Share, _ body: @Sendable (Machine) async throws -> Fate) async throws {
        try await enter(share)
        do { try await perform(share, body) } catch { leave(); throw error }
        leave()
    }

    enum Fate: Sendable { case stays, goes, kept }

    private func perform(_ share: Share, _ body: @Sendable (Machine) async throws -> Fate) async throws {
        if let old = live {
            var use = old.share === share && !share.spec.newEachTest
            if use, !(await old.machine.answers()) { say("\(old.machine.vm.name) does not answer, taking a new VM"); use = false }
            if use { do { try await old.machine.tidy(share.spec.between) } catch { say("\(old.machine.vm.name) could not be tidied up after the test, taking a new VM: \(error)"); use = false } }
            if !use { live = nil; await old.machine.remove() }
        }
        if live == nil { live = (share, try await Machine.start(share.spec)) }
        switch try await body(live!.machine) {
        case .stays: break
        case .goes: let m = live!.machine; live = nil; await m.remove()
        case .kept: live = nil
        }
    }

    /// The tests of the share are over.
    func end(_ share: Share) async {
        guard live?.share === share || busy else { return }
        // Not the task of the test: it may be cancelled, and the machine has to go anyway.
        await Task { try? await enter(share); if let l = live, l.share === share { live = nil; await l.machine.remove() }; leave() }.value
    }
}
