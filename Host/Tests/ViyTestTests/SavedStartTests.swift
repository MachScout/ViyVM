import Foundation
import Synchronization
import Testing
import ViyProtocol
@testable import ViyTest

/// The decisions of `.saved`, with machines that are only words.
@Suite struct SavedStartTests {
    /// What there is, and what was done with it.
    final class World: Sendable {
        struct State { var image: String?; var locked = false; var makeFails: String?; var trouble: [any Error] = []; var done: [String] = []; var told: [String] = [] }
        let state: Mutex<State>
        let past = SavedStart<String>.Past()
        init(_ change: (inout State) -> Void = { _ in }) { var s = State(); change(&s); state = Mutex(s) }
        var done: [String] { state.withLock { let d = $0.done; $0.done = []; return d } }
        var told: [String] { state.withLock { let d = $0.told; $0.told = []; return d } }
        func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }

        func machine(_ use: String = "a") async throws -> String {
            try await SavedStart<String>(use: use, past: past, isLocked: { self.state.withLock { $0.locked } }, tell: { t in self.state.withLock { $0.told.append(t) } },
                find: { self.state.withLock { $0.image } },
                make: { try self.state.withLock { s in
                    s.done.append("make")
                    if let why = s.makeFails { throw NotSaved(why: why) }
                    s.image = "ready"; return "ready"
                } },
                resume: { image in try self.state.withLock { s in
                    s.done.append("resume")
                    if !s.trouble.isEmpty { throw s.trouble.removeFirst() }
                    return "resumed \(image)"
                } },
                boot: { self.state.withLock { $0.done.append("boot") }; return "booted" },
                discard: { _ in self.state.withLock { $0.done.append("discard"); $0.image = nil } }).machine()
        }
    }
    let silent = ViyError(.guestNotConnected, "The guest tools did not answer."), refused = ViyError(.vmFailed, "The saved state can't be resumed: invalid argument")

    @Test func theFirstMachineMakesItAndAllGoOnFromIt() async throws {
        let w = World()
        #expect(try await w.machine() == "resumed ready" && w.done == ["make", "resume"])
        #expect(try await w.machine() == "resumed ready" && w.done == ["resume"] && w.told.isEmpty)
    }

    @Test func aLockedMacBootsAndMakesNothing() async throws {
        let w = World { $0.locked = true }
        #expect(try await w.machine() == "booted" && w.done == ["boot"])
        let told = w.told
        #expect(told.count == 1 && told[0].contains("the screen of this Mac is locked"))
        w.set { $0.locked = false }
        #expect(try await w.machine() == "resumed ready")
    }

    @Test func whatCouldNotBeSavedIsNotTriedAgainInThisRun() async throws {
        let w = World { $0.makeFails = "the disk is full" }
        #expect(try await w.machine() == "booted" && w.done == ["make", "boot"])
        let told = w.told
        #expect(told.count == 1 && told[0].contains("the disk is full"))
        #expect(try await w.machine() == "booted" && w.done == ["boot"] && w.told.isEmpty)
        // Another image has its own luck.
        w.set { $0.makeFails = nil }
        #expect(try await w.machine("b") == "resumed ready")
    }

    @Test func aRefusedStateIsThrownAwayAndMadeAnewOnce() async throws {
        let w = World { [refused] in $0.image = "ready"; $0.trouble = [refused, refused] }
        #expect(try await w.machine() == "booted" && w.done == ["resume", "discard", "boot"])
        #expect(w.told.first?.contains("invalid argument") == true)
        // The new one is refused too: something else is wrong, and every try costs a minute.
        #expect(try await w.machine() == "booted" && w.done == ["make", "resume", "discard", "boot"])
        #expect(try await w.machine() == "booted" && w.done == ["boot"])
    }

    @Test func silentGuestToolsAreChanceOnceAndABadStateTwice() async throws {
        let w = World { [silent] in $0.image = "ready"; $0.trouble = [silent] }
        #expect(try await w.machine() == "booted" && w.done == ["resume", "boot"] && w.told.count == 1)
        #expect(try await w.machine() == "resumed ready" && w.done == ["resume"])
        w.set { [silent] in $0.trouble = [silent, silent] }
        #expect(try await w.machine() == "booted" && w.done == ["resume", "boot"])
        #expect(try await w.machine() == "booted" && w.done == ["resume", "discard", "boot"])
        #expect(try await w.machine() == "resumed ready" && w.done == ["make", "resume"])
    }

    @Test func theStateIsNotToBlameForEverything() async throws {
        let w = World { $0.image = "ready"; $0.trouble = Array(repeating: ViyError(.identityInUse, "\"kept\" is running with the same network address."), count: 3) }
        for _ in 0..<3 { #expect(try await w.machine() == "booted" && w.done == ["resume", "boot"]) }
        #expect(w.told.allSatisfy { $0.contains("kept") })
        #expect(try await w.machine() == "resumed ready")
        _ = w.done

        // No place for a VM: a boot would find none either.
        w.set { $0.trouble = [VMTestError(message: "No place", cause: ViyError(.vmLimit, "two"))] }
        await #expect(throws: VMTestError.self) { try await w.machine() }
        #expect(w.done == ["resume"])
        w.set { $0.trouble = [CancellationError()] }
        await #expect(throws: CancellationError.self) { try await w.machine() }
        #expect(w.done == ["resume"])
    }

    @Test func aBootThatFailsIsAFault() async throws {
        let s = SavedStart<String>(use: "a", past: .init(), isLocked: { false }, tell: { _ in }, find: { nil }, make: { throw ViyError(.badVM, "no nvram") }, resume: { $0 }, boot: { "booted" }, discard: { _ in })
        await #expect(throws: ViyError.self) { try await s.machine() }
    }
}
