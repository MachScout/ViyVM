import Foundation
import Synchronization
import ViyCore
import ViyProtocol

/// How a machine of `.vm(…)` begins.
public enum MachineStart: Sendable {
    /// macOS boots, as after switching on.
    case boot
    /// macOS goes on from a desktop that was saved when it was ready, in seconds. The first run saves it, which takes one to three minutes, and it is
    /// saved anew when something it rests on has changed. When it can't go on, the machine boots, and the output says why.
    /// All machines begin in the same moment: with the same boot session, processes, open files and identity.
    case saved
}

/// Why a desktop could not be saved. The machine boots then.
struct NotSaved: Error { var why: String }

/// Decides when a ready image is made, when it is thrown away, and when a machine boots instead. What it does with VMs is given to it, so that
/// the decisions can be tried without them.
struct SavedStart<M: Sendable>: Sendable {
    /// What the ready image is for: the image and everything it was told.
    let use: String
    let past: Past
    var isLocked: @Sendable () -> Bool = { MacScreen.isLocked }
    var tell: @Sendable (String) -> Void = { say($0) }
    /// The ready image that is there and up to date.
    let find: @Sendable () async throws -> String?
    /// Boots, saves, and gives the name of the image. Throws `NotSaved` when only the saving failed.
    let make: @Sendable () async throws -> String
    let resume: @Sendable (String) async throws -> M
    let boot: @Sendable () async throws -> M
    let discard: @Sendable (String) async -> Void

    func machine() async throws -> M {
        if past[use].gaveUp { return try await boot() }
        // Nothing is made either: a locked Mac could not use it.
        if isLocked() { return try await boot(because: "the screen of this Mac is locked, and a saved desktop goes on only while it is unlocked") }
        let image: String
        if let there = try await find() { image = there } else {
            do { image = try await make() } catch let e as NotSaved {
                past.change(use) { $0.gaveUp = true }
                return try await boot(because: "the desktop was not saved, so all machines of this run boot: \(e.why)")
            }
            past.change(use) { $0.made = true }
        }
        do {
            let machine = try await resume(image)
            past.change(use) { $0.failures = 0 }
            return machine
        } catch {
            let cause = error as? ViyError ?? (error as? VMTestError)?.cause
            // Without a free place a boot would only wait for one once more.
            if error is CancellationError || Task.isCancelled || cause?.code == .vmLimit { throw error }
            let why = cause?.message ?? "\(error)"
            if cause?.code == .identityInUse { return try await boot(because: why) }
            if isLocked() { return try await boot(because: "the screen of this Mac was locked") }
            past.change(use) { $0.failures += 1 }
            // macOS refused it, which it will do again. Guest tools that are silent once are chance, twice in a row they are a bad state.
            guard cause?.code == .vmFailed || past[use].failures >= 2 else { return try await boot(because: why) }
            await discard(image)
            guard past[use].made else { return try await boot(because: "\(why) The saved desktop is thrown away, the next machine makes a new one") }
            past.change(use) { $0.gaveUp = true }
            return try await boot(because: "\(why) It was saved in this run, so there is no second try: all machines of this run boot")
        }
    }

    private func boot(because why: String) async throws -> M { tell("booting instead of going on from a saved desktop: \(why)"); return try await boot() }

    /// What this process has seen of each use.
    final class Past: Sendable {
        struct Entry { var made = false, gaveUp = false, failures = 0 }
        private let entries = Mutex<[String: Entry]>([:])
        subscript(use: String) -> Entry { entries.withLock { $0[use] ?? Entry() } }
        func change(_ use: String, _ body: (inout Entry) -> Void) { entries.withLock { body(&$0[use, default: Entry()]) } }
    }
}

extension Machine {
    private static let past = SavedStart<Machine>.Past()

    /// `image` is the one of the person or the prepared one; `boot` makes a machine of it in the usual way.
    static func saved(_ spec: MachineSpec, _ image: String, _ host: Host, _ lock: TestLock, boot: @escaping @Sendable () async throws -> Machine) async throws -> Machine {
        let home = host.home, base = spec.image.base
        // Not hashValue, which is another one in each process.
        let conditions = spec.conditions.map { String(reflecting: $0) }
        let mark = try await blocking { try ReadyMark.ofTests(home, image, base: base, prepared: spec.image.preparationName, network: spec.network, conditions: conditions, version: host.version) }
        @Sendable func delete(_ name: String) { do { try home.delete(.images, name) } catch { say("could not delete \(name): \(error)") } }
        return try await SavedStart<Machine>(use: "\(base), \(mark.use)", past: past, find: {
            try await blocking {
                let (fits, gone) = home.readyImages(for: mark)
                for g in gone { say("the saved desktop \(g.name) \(g.why), deleting it"); delete(g.name) }
                return fits
            }
        }, make: {
            do { try await blocking { try home.checkRoomForState(of: home.open(.images, image)) } } catch { throw NotSaved(why: (error as? ViyError)?.message ?? "\(error)") }
            say("saving a ready desktop of \(image) for this and later runs")
            let name = mark.name(for: image), machine = try await boot()
            do {
                try await blocking {
                    if !(try home.waitUntilCalm(machine.vm.name)) { say("\(machine.vm.name) did not come to rest, saving it as it is") }
                    try home.makeReady(machine.vm.name, name: name, mark: mark)
                }
            } catch { await machine.remove(); throw NotSaved(why: (error as? ViyError)?.message ?? "\(error)") }
            await machine.remove()
            return name
        }, resume: { ready in
            let machine = try await start(ready, called: base, network: spec.network, saved: true, host, lock)
            // They are in the saved state already. This begins a named time anew, and tells the VM what to go back to between tests.
            do { try await VMCondition.apply(spec.conditions, to: machine.vm) } catch { await machine.remove(); throw error }
            try await blocking { home.markUsed(ready) }
            return machine
        }, boot: boot, discard: { ready in try? await blocking { delete(ready) } }).machine()
    }
}
