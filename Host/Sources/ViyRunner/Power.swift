import ViyProtocol

/// The state of the VM, and the ways between running, paused and going down. Virtualization.framework takes its time for a pause, and only
/// one such change goes on at a time, so the state always says what the machine really does.
@MainActor final class Power {
    /// What the framework does.
    struct Machine { var pause, resume: @MainActor () async throws -> Void }
    var machine = Machine(pause: {}, resume: {})
    var onChange: (VMState) -> Void = { _ in }
    var state = VMState.starting { didSet { if state != oldValue { onChange(state) } } }
    var runs: Bool { state == .running || state == .guestReady }
    private var changing = false

    private func alone<T: Sendable>(within seconds: Double = .infinity, _ job: @MainActor () async throws -> T) async throws -> T {
        let began = ContinuousClock.now
        while changing, began.duration(to: .now) / .seconds(1) < seconds { try? await Task.sleep(for: .milliseconds(5)) }
        guard !changing else { return try await job() }
        changing = true
        defer { changing = false }
        return try await job()
    }

    /// After the input that came before, so that no key stays pressed. That may take minutes, so `may` is asked at once and again right before
    /// the pause: a person may have taken control since, or an update may have begun.
    func pause(after queue: ActionQueue, may: @escaping @MainActor () throws -> Void) async throws {
        try may()
        try await queue.runForClient { [self] in try may(); try await pause() }
    }

    func pause() async throws {
        try await alone {
            if state == .paused { return }
            @MainActor func check() throws { guard runs else { throw ViyError(.vmNotRunning, "The VM can't be paused while its state is \(state.rawValue).") } }
            try check()
            try await machine.pause()
            // It may have ended meanwhile, and that must not be written over.
            try check()
            state = .paused
        }
    }

    /// False when it was not paused.
    func resume() async throws -> Bool {
        try await alone {
            guard state == .paused else {
                guard runs else { throw ViyError(.vmNotRunning, "The VM is not paused; its state is \(state.rawValue).") }
                return false
            }
            try await machine.resume()
            guard state == .paused else { throw ViyError(.vmNotRunning, "The VM was switched off meanwhile.") }
            state = .running
            return true
        }
    }

    /// Before the VM is stopped or saved. With `goOn` a paused one goes on first, because only a VM that runs can shut down.
    /// Returns what to go back to when it does not work, or nil when the VM is off already.
    func leave(for next: VMState, goOn: Bool) async throws -> VMState? {
        // Switching off is the way out, also when the framework never answers.
        try await alone(within: goOn ? .infinity : 5) {
            // A save ends by itself, with the VM off or running again.
            while goOn, state == .saving { try? await Task.sleep(for: .milliseconds(50)) }
            if state.isOff { return nil }
            guard next != .saving || runs || state == .paused else { throw ViyError(.vmNotRunning, "The VM can't be saved while its state is \(state.rawValue).") }
            var before = state
            if state == .paused, goOn {
                try await machine.resume()
                if state.isOff { return nil }
                before = .running
            }
            state = next
            return before
        }
    }
}

extension ActionQueue {
    /// A change that a client asks for and that may wait minutes for the input before it. The client is told that its answer will still come,
    /// and when it has gone away nothing is done: nobody would know of it.
    func runForClient<T: Sendable>(every seconds: Double = 10, _ job: @escaping @MainActor () async throws -> T) async throws -> T {
        let ping = ClientServer.ping
        let beat = Task { while (try? await Task.sleep(for: .seconds(seconds))) != nil, ping() {} }
        defer { beat.cancel() }
        return try await run(always: true) {
            guard ping() else { throw ViyError(.timeout, "Whoever asked for this has gone away, so nothing was done.") }
            return try await job()
        }
    }
}
