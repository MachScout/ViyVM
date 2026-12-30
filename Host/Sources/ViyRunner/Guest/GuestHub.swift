import Foundation
import Synchronization
import Virtualization
import ViyProtocol

/// Listens for the guest tools and keeps the newest connection of each part.
///
/// Any program in the VM can call and say that it is a part of the guest tools. So a call is only a sign that somebody is there: the hub dials
/// back, to a port where only the real daemon can listen (see `DialedLink`). Guest tools made before that still get the connection they made,
/// but not in a VM whose guest tools have proven themselves once.
@MainActor final class GuestHub: NSObject, VZVirtioSocketListenerDelegate {
    private(set) var parts: [PeerRole: GuestConnection] = [:]
    private var known: Set<PeerRole> = []
    private let listener = VZVirtioSocketListener()
    private let log: EventLog
    var onChange: () -> Void = {}
    /// Once, when a part has proven itself for the first time in this VM.
    var onProven: () -> Void = {}
    /// Connects to this port. Nil when the guest does not answer there.
    typealias Dialer = @MainActor (_ port: UInt32, @escaping @MainActor (FrameSocket?) -> Void) -> Void
    private var dialer: Dialer?
    /// What the threads of the connections have to know.
    private struct Rules { var proven: Bool, dials = false }
    private let rules: Mutex<Rules>
    /// Parts that are being dialed, with the port of a call that came meanwhile: the guest may have given up waiting at the first one.
    private var dialing: [PeerRole: UInt32?] = [:]
    /// Should macOS not tell how a dial has ended, it would hold up all later calls of its part.
    private let dialTimeout: Double

    init(log: EventLog, proven: Bool = false, dialTimeout: Double = 3) { self.log = log; self.dialTimeout = dialTimeout; rules = Mutex(Rules(proven: proven)); super.init(); listener.delegate = self }

    func listen(on device: VZVirtioSocketDevice) {
        dial(with: { [weak device] port, done in
            guard let device else { return done(nil) }
            device.connect(toPort: port) { r in
                // The framework calls on the queue of the VM, which is the main one.
                let fd = if case .success(let c) = r { dup(c.fileDescriptor) } else { Int32(-1) }
                MainActor.assumeIsolated { done(fd < 0 ? nil : FrameSocket(fd: fd)) }
            }
        })
        device.setSocketListener(listener, forPort: guestPort)
    }

    func dial(with d: @escaping Dialer) { dialer = d; rules.withLock { $0.dials = true } }

    private nonisolated static let impostor = ViyError(.toolsOutdated, "Something in the VM calls as the guest tools, but can't prove it as they did before.", hint: "If older guest tools were installed there, install those of this ViyVM again from their disk.")

    /// On the thread of a connection that the guest has made.
    private nonisolated func called(_ hello: Hello) throws {
        let r = rules.withLock { $0 }
        if r.dials, hello.capabilities.contains(.dialed), let port = hello.port, DialedLink.ports.contains(port) {
            let role = hello.role
            Task { @MainActor in self.dial(role, port) }
            throw DialedLink.comesBack
        }
        if r.proven { throw Self.impostor }
    }

    private func dial(_ role: PeerRole, _ port: UInt32) {
        guard dialing[role] == nil else { dialing[role] = .some(port); return }
        guard let dialer else { return }
        dialing[role] = .some(nil)
        var ended = false
        dialer(port) { [self] socket in
            // One that comes too late is hung up: another may be on its way.
            if ended { socket?.shutdown(); return }
            ended = true
            guard let socket else { return settled(role, false) }
            serve(socket, wanted: role)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + dialTimeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !ended else { return }
                ended = true
                ViyRunner.log("no answer at port \(port) of the guest for its \(role.rawValue) part")
                self.settled(role, false)
            }
        }
    }

    private func settled(_ role: PeerRole, _ linked: Bool) {
        if let next = dialing.removeValue(forKey: role), let port = next, !linked { dial(role, port) }
    }

    nonisolated func listener(_ l: VZVirtioSocketListener, shouldAcceptNewConnection c: VZVirtioSocketConnection, from d: VZVirtioSocketDevice) -> Bool {
        // The framework closes its descriptor with the connection object; ours lives as long as we need.
        let fd = dup(c.fileDescriptor)
        guard fd >= 0 else { return false }
        MainActor.assumeIsolated { serve(FrameSocket(fd: fd)) }
        return true
    }

    func serve(_ socket: FrameSocket, wanted: PeerRole? = nil) {
        #if DEBUG
        socket.record("guest")
        #endif
        // So many events may wait to be taken in; then their sender waits. Raised one by one: a semaphore that ends below its first value ends the process.
        let room = DispatchSemaphore(value: 0)
        for _ in 0..<1000 { room.signal() }
        GuestConnection.serve(socket, wanted: wanted, .init(
            opened: { c in Task { @MainActor in self.attach(c) } },
            event: { c, e in
                let e = e.cut()
                room.wait()
                Task { @MainActor in defer { room.signal() }; if self.parts[c.hello.role] === c, c.hello.role == .session { self.log.append(e) } }
            },
            closed: { c in Task { @MainActor in self.detach(c) } },
            called: { try self.called($0) },
            settled: { linked in if let wanted { Task { @MainActor in self.settled(wanted, linked) } } }))
    }

    private func attach(_ c: GuestConnection) {
        let role = c.hello.role
        if c.proven {
            if rules.withLock({ let first = !$0.proven; $0.proven = true; return first }) {
                // Whoever has called as another part before was not one.
                for (r, other) in parts where !other.proven && r != role { other.close() }
                onProven()
            }
        } else if rules.withLock({ $0.proven }) { return c.close() }
        if paused { c.pause(true) }
        let old = parts.updateValue(c, forKey: role)
        old?.close()
        log.append(GuestEvent(.guestConnected, source: .host, details: role.rawValue))
        // Whatever happened in between was not recorded.
        if role == .session, known.contains(role) { log.append(GuestEvent(.eventsGap, source: .host, details: "guest reconnected")) }
        known.insert(role)
        onChange()
    }

    private func detach(_ c: GuestConnection) {
        guard parts[c.hello.role] === c else { return }
        parts[c.hello.role] = nil
        log.append(GuestEvent(.guestDisconnected, source: .host, details: c.hello.role.rawValue))
        onChange()
    }

    /// A pause without a save ends no links: they are there again with the VM.
    func pause(_ on: Bool) { paused = on; parts.values.forEach { $0.pause(on) } }
    /// Also for a part whose link was made just before the pause, and comes here after it.
    private var paused = false
    /// Once the VM stands still.
    func interrupt() { parts.values.forEach { $0.interrupt() } }

    /// Ends the links before the VM is paused for a save. With open ones macOS 13.6 now and then (3 of about 70 times) never got a new one
    /// after it went on: the call to connect hung in its kernel, for all programs there. The guest tools dial again after half a second, which is after the pause.
    /// Not a full cure: with this it was 1 of 100. Seen in a VM that hung so: both were told to hang up in the same millisecond, so most likely both dialed
    /// at the same moment, half a second after the VM went on.
    func hangUp() async {
        parts.values.forEach { $0.close() }
        let end = ContinuousClock.now + .milliseconds(300)
        while !parts.isEmpty, .now < end { try? await Task.sleep(for: .milliseconds(5)) }
        // The guest has to close its ends too.
        try? await Task.sleep(for: .milliseconds(50))
    }

    /// Whether somebody is logged in at the screen. Nil when no part of the guest tools can tell.
    func loggedIn() async -> Bool? {
        // It runs in the session of a user.
        if parts[.session] != nil { return true }
        guard let root = parts[.root], root.hello.capabilities.contains(.session), let a = try? await root.call("session.get", timeout: 3), let now = try? a.decode() as ScreenUser else { return nil }
        return now.user != nil
    }

    /// The two parts don't call in at the same moment.
    func wait(for role: PeerRole, seconds: Double = 5) async {
        let end = ContinuousClock.now + .seconds(seconds)
        while parts[role] == nil, .now < end { do { try await Task.sleep(for: .milliseconds(20)) } catch { return } }
    }

    func call(_ role: PeerRole, _ method: String, _ params: JSONValue = .object([:]), timeout: Double = 10) async throws -> JSONValue {
        guard let c = parts[role] else { throw GuestConnection.gone }
        return try await c.call(method, params, timeout: timeout)
    }
}
