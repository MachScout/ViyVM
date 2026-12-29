import Foundation
import Synchronization
import Testing
import ViyProtocol

/// Gives a suite or a test a machine of its own. See `Trait.vm`.
public struct VMTrait: SuiteTrait, TestTrait, TestScoping {
    let spec: MachineSpec
    /// Tells this `.vm` from another one, in the copies that nested suites get.
    private let id = UUID()
    /// Of the suites around, by `id`.
    @TaskLocal private static var shares: [UUID: Stage.Share] = [:]

    init(spec: MachineSpec) { self.spec = spec }

    /// Suites inside, in other files too, use the same machine.
    public var isRecursive: Bool { true }
    public func scopeProvider(for test: Test, testCase: Test.Case?) -> VMTrait? { self }

    public func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        // The innermost `.vm` counts.
        guard test.vmTrait?.id == id else { return try await function() }
        guard let share = Self.shares[id] else {
            // The outermost suite with it, or a single test: its machine goes when all inside is over.
            let share = Stage.Share(spec)
            var shares = Self.shares
            shares[id] = share
            do {
                try await Self.$shares.withValue(shares) {
                    if testCase == nil { try await function() } else { try await Self.run(share, test, testCase, function) }
                }
            } catch { await Stage.shared.end(share); throw error }
            return await Stage.shared.end(share)
        }
        guard testCase != nil else { return try await function() }
        try await Self.run(share, test, testCase, function)
    }

    private static func run(_ share: Stage.Share, _ test: Test, _ testCase: Test.Case?, _ function: @Sendable () async throws -> Void) async throws {
        do {
            try await Stage.shared.turn(share) { machine in
                let spec = share.spec, vm = machine.vm, report = Report(vm, machine.host, record: spec.record)
                vm.turn(of: test, ends: false)
                await report.begin()
                let failed = Flag()
                var other: (any Error)?
                do {
                    try await issues(failed).provideScope(for: test, testCase: testCase) { try await VM.$running.withValue(vm) { try await function() } }
                } catch let e as VMTestError {
                    failed.raise()
                    // Shown here, on the line of the step; thrown on, it would be shown once more without it.
                    Issue.record(e, sourceLocation: e.sourceLocation ?? test.sourceLocation)
                } catch { failed.raise(); other = error }
                await report.end(failed: failed.isUp, of: test)
                vm.turn(of: test, ends: true)
                var fate = failed.isUp && spec.newAfterFailure ? Stage.Fate.goes : .stays
                if failed.isUp, spec.keepOnFailure, share.firstFailure.lower() { fate = await keep(machine, test) }
                if let other {
                    // A test that is stopped or skipped ends as Swift Testing wants it, and the machine as told.
                    share.thrown.withLock { $0 = other }
                }
                return fate
            }
        } catch let e as VMTestError {
            Issue.record(e, sourceLocation: e.sourceLocation ?? test.sourceLocation)
        } catch let e as ViyError {
            Issue.record(VMTestError(message: "The VM is not ready for the test. \(e.told)", cause: e), sourceLocation: test.sourceLocation)
        }
        if let e = share.thrown.withLock({ let e = $0; $0 = nil; return e }) { throw e }
    }

    private static func keep(_ machine: Machine, _ test: Test) async -> Stage.Fate {
        let name = machine.vm.name
        do {
            try await machine.keep()
            Attachment.record("The VM was saved at the failure.\nGo on from there: viy start \(name)\(Host.there)\nDelete it: viy delete \(name)\(Host.there)\n", named: "machine.txt", sourceLocation: test.sourceLocation)
            say("\(name) was saved at the failure: viy start \(name)\(Host.there)")
            return .kept
        } catch { say("the state of \(name) was not saved: \(error)"); return .goes }
    }

    /// Notices failed `#expect` and `#require`, which throw nothing or come from somewhere else.
    private static func issues(_ failed: Flag) -> IssueHandlingTrait { .compactMapIssues { i in if i.isFailure { failed.raise() }; return i } }
}

final class Flag: Sendable {
    private let up: Mutex<Bool>
    init(_ on: Bool = false) { up = Mutex(on) }
    var isUp: Bool { up.withLock { $0 } }
    func raise() { up.withLock { $0 = true } }
    /// True for the one who lowers it.
    func lower() -> Bool { up.withLock { let was = $0; $0 = false; return was } }
}

extension Test { var vmTrait: VMTrait? { traits.lazy.compactMap { $0 as? VMTrait }.last } }

/// When a machine is made anew.
public enum Fresh: Sendable { case eachSuite, eachTest }
public enum AfterFailure: Sendable { case sameMachine, newMachine }

extension Trait where Self == VMTrait {
    /// A machine for everything inside: a new copy of the image, deleted at the end. Tests take turns, because the screen and the focus are one.
    ///
    /// - fresh: `.eachTest` gives every test a new machine.
    /// - afterFailure: `.newMachine` gives the test after a failed one a new machine.
    /// - keepOnFailure: the machine of the first failure is saved, and `viy start` goes on from that moment. A person deletes it.
    /// - network: control over the network, for `vm.network`, connections and lookups.
    /// - record: a film of every test in its report.
    /// - start: `.saved` goes on from a saved desktop in seconds instead of booting, which makes `fresh: .eachTest` cheap. What such machines have in common is told at `MachineStart.saved`.
    /// - conditions: what applications find in it, such as the language or the time.
    /// - between: runs before each test but the first on a machine, after its applications were ended.
    public static func vm(_ image: VMImage, fresh: Fresh = .eachSuite, afterFailure: AfterFailure = .sameMachine, keepOnFailure: Bool = false, network: Bool = false, record: Bool = false,
                          start: MachineStart = .boot, conditions: [VMCondition] = [], between: (@Sendable (VM) async throws -> Void)? = nil) -> VMTrait {
        VMTrait(spec: MachineSpec(image: image, newEachTest: fresh == .eachTest, newAfterFailure: afterFailure == .newMachine, keepOnFailure: keepOnFailure, network: network, record: record, start: start, conditions: conditions, between: between))
    }
}
