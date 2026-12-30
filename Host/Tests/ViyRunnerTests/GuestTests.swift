import Foundation
import Synchronization
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

@Suite @MainActor struct EventLogTests {
    private func log(_ n: Int, capacity: Int = 10) -> EventLog {
        let l = EventLog(capacity: capacity, run: "r")
        for i in 0..<n { l.append(GuestEvent(i % 2 == 0 ? .windowOpened : .appLaunched, source: .diff, details: "\(i)")) }
        return l
    }

    @Test func readsOnFromACursor() throws {
        let l = log(5)
        let first = try l.page(.init(since: "r-0", limit: 2))
        #expect(first.events.map(\.seq) == [1, 2] && first.remaining == 3 && first.cursor == "r-2")
        let rest = try l.page(.init(since: first.cursor))
        #expect(rest.events.map(\.seq) == [3, 4, 5] && rest.remaining == 0 && rest.cursor == "r-5")
        #expect(try l.page(.init(since: rest.cursor)).events.isEmpty)
        #expect(try l.page(.init(limit: 2)).events.map(\.seq) == [4, 5])
    }

    @Test func filterMovesTheCursorPastSkippedEvents() throws {
        let page = try log(5).page(.init(since: "r-0", types: [.appLaunched]))
        #expect(page.events.map(\.seq) == [2, 4] && page.cursor == "r-5" && page.remaining == 0)
    }

    @Test func missingEventsAreReportedEvenThroughAFilter() throws {
        let l = log(30)
        for since in ["r-1", "other-29", "r-99"] {
            let page = try l.page(.init(since: since, types: [.appLaunched]))
            #expect(page.events.first?.event.type == .eventsGap, "\(since)")
            #expect(page.cursor == "r-30")
        }
        // Nothing is lost when the cursor is just before the oldest event.
        let oldest = try l.page(.init(limit: 1000)).events.first!.seq
        #expect(try l.page(.init(since: "r-\(oldest - 1)")).events.first?.seq == oldest)
        #expect(throws: ViyError.self) { try l.page(.init(since: "nonsense")) }
    }

    @Test func eventsSurviveJSON() throws {
        let e = VMEvent(seq: 3, ts: Date(timeIntervalSince1970: 1_700_000_000.25), event: GuestEvent(.windowMoved, source: .sls, from: Rect(x: 1, y: 2, width: 3, height: 4)))
        #expect(try JSONDecoder().decode(VMEvent.self, from: JSONEncoder().encode(e)) == e)
    }
}

final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}

/// The two ends of a connected socket.
func socketPair() -> (FrameSocket, FrameSocket) {
    var fds: [Int32] = [0, 0]
    precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
    return (FrameSocket(fd: fds[0]), FrameSocket(fd: fds[1]))
}

@MainActor func eventually(_ seconds: Double = 2, _ check: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < end { if check() { return true }; try? await Task.sleep(for: .milliseconds(5)) }
    return check()
}

@Suite @MainActor struct PausedTests {
    @Test func onlyWhatThisMacCanAnswerIsDone() throws {
        for m in ["vm.exec", "vm.input", "vm.elements", "vm.changes", "vm.wait_for", "vm.copy", "vm.type_credential", "vm.record_start", "vm.permission", "vm.conditions", "vm.brand_new"] {
            #expect(throws: ViyError.self, "\(m)") { try Paused.refuse(m, .paused) }
            for s in [VMState.starting, .running, .guestReady] { try Paused.refuse(m, s) }
        }
        for m in ["vm.state", "vm.screenshot", "vm.events", "vm.stop", "vm.resume", "vm.pause", "vm.net_set"] { try Paused.refuse(m, .paused) }
        #expect(Paused.answers.allSatisfy { Sorting.knows($0) })
    }

    /// The guest can't answer pings then. Without this the link was lost 15 seconds after each pause.
    @Test func theLinkHoldsOverAPause() async throws {
        let (host, guest) = socketPair(), closed = Flag(), link = Mutex<GuestConnection?>(nil)
        GuestConnection.serve(host, ping: 0.03, timeout: 2, .init(opened: { c in link.withLock { $0 = c } }, event: { _, _ in }, closed: { _ in closed.set() }))
        try guest.send(.hello(Hello(role: .session, version: "1")))
        #expect(await eventually { link.withLock { $0 } != nil })
        let c = try #require(link.withLock { $0 })
        c.pause(true)
        await #expect { try await c.call("x", timeout: 0.05) } throws: { ($0 as? ViyError)?.code == .vmPaused }
        try await Task.sleep(for: .milliseconds(2500))
        #expect(!closed.isSet)
        c.pause(false)
        // Whoever stays silent after it is gone, as before.
        #expect(await eventually(5) { closed.isSet })
    }
}

@Suite @MainActor struct PausedLinkTests {
    /// Gives the hub its one part.
    private func link(_ hub: GuestHub) async throws -> FrameSocket {
        let (host, guest) = socketPair()
        hub.serve(host); try guest.send(.hello(Hello(role: .root, version: "1")))
        #expect(await eventually { hub.parts[.root] != nil })
        #expect(try await heard(guest) == .welcome(Welcome()))
        return guest
    }
    /// Not on the main actor, which the other side needs.
    private func heard(_ guest: FrameSocket) async throws -> Message? { try await Task.detached { try guest.receiveMessage() }.value }
    private func code(_ job: () async throws -> Void) async -> ViyError? { do { try await job(); return nil } catch { return error as? ViyError } }

    @Test func aPauseAnswersWhoeverWaitsAndNothingIsSentDuringIt() async throws {
        let hub = GuestHub(log: EventLog(run: "r")), guest = try await link(hub), began = ContinuousClock.now
        let long = Task { try await hub.call(.root, "exec.run", timeout: 10) }
        guard case .request(let r)? = try await heard(guest) else { Issue.record("no request"); return }
        hub.pause(true); hub.interrupt()
        #expect(await code { _ = try await long.value } == Paused.interruption)
        #expect(await code { _ = try await hub.call(.root, "element.act", timeout: 10) } == Paused.refusal)
        #expect(began.duration(to: .now) < .seconds(8))
        // The answer that comes after the pause finds nobody, and the next thing the guest hears is what is asked then.
        hub.pause(false)
        try guest.send(.response(Response(id: r.id, result: .null)))
        let next = Task { try await hub.call(.root, "after", timeout: 5) }
        guard case .request(let n)? = try await heard(guest) else { Issue.record("no request"); return }
        #expect(n.method == "after")
        try guest.send(.response(Response(id: n.id, result: .int(1))))
        #expect(try await next.value == .int(1))
    }

    @Test func aPartThatComesDuringAPauseIsPausedToo() async throws {
        let hub = GuestHub(log: EventLog(run: "r"))
        hub.pause(true)
        let guest = try await link(hub)
        #expect(await code { _ = try await hub.call(.root, "x", timeout: 0.2) } == Paused.refusal)
        guest.shutdown()
    }

    @Test func namesAreForgottenAfterThePause() async throws {
        let hub = GuestHub(log: EventLog(run: "r")), guest = try await link(hub), names = OldNames(hub), asked = Mutex<[String]>([]), began = ContinuousClock.now
        hub.pause(true)
        await names.rulesChanged(); await names.rulesChanged()
        // Not the six seconds of a guest that doesn't answer.
        #expect(began.duration(to: .now) < .seconds(5))
        hub.pause(false)
        Thread.detachNewThread { while case .request(let r)? = (try? guest.receiveMessage()) ?? nil { asked.withLock { $0.append(r.method) }; try? guest.send(.response(Response(id: r.id, result: .null))) } }
        await names.forget(); await names.forget()
        #expect(asked.withLock { $0 } == ["net.forget_names"])
        guest.shutdown()
    }

    @Test func aPauseEndsACopy() async throws {
        let hub = GuestHub(log: EventLog(run: "r")), guest = try await link(hub), transfers = TransferHub(), (near, far) = socketPair(), began = ContinuousClock.now
        let copy = Task {
            try await transfers.run(ask: { token in
                let (a, b) = (near, far)
                try b.send([.json(Data(token.utf8))]); transfers.accept(a)
                return try await hub.call(.root, "files.transfer", timeout: 10)
            }) { s in guard try s.receive() != nil else { throw Transfer.broken } }
        }
        guard case .request? = try await heard(guest) else { Issue.record("no request"); return }
        try await Task.sleep(for: .milliseconds(200))
        hub.pause(true); hub.interrupt()
        #expect(await code { try await copy.value }?.code == .vmPaused)
        #expect(began.duration(to: .now) < .seconds(8))
        guest.shutdown(); far.shutdown()
    }
}

@Suite @MainActor struct GuestHubTests {
    let log = EventLog(run: "r")
    private func types() -> [EventType] { try! log.page(.init(since: "r-0")).events.map(\.event.type) }

    private func connect(_ hub: GuestHub, _ hello: Hello) throws -> FrameSocket {
        let (host, guest) = socketPair()
        hub.serve(host)
        try guest.send(.hello(hello))
        return guest
    }

    @Test func callsReachTheGuest() async throws {
        let hub = GuestHub(log: log)
        await #expect(throws: GuestConnection.gone) { try await hub.call(.root, "x") }
        let guest = try connect(hub, Hello(role: .root, version: "1"))
        #expect(try guest.receiveMessage() == .welcome(Welcome()))
        #expect(await eventually { hub.parts[.root] != nil })
        Thread.detachNewThread {
            // Answers out of order.
            guard case .request(let a)? = try? guest.receiveMessage(), case .request(let b)? = try? guest.receiveMessage() else { return }
            for r in [b, a] { try? guest.send(.response(r.method == "bad" ? Response(id: r.id, error: ViyError(.badRequest, "no")) : Response(id: r.id, result: r.params))) }
        }
        async let good = hub.call(.root, "echo", .int(7))
        async let bad = hub.call(.root, "bad")
        #expect(try await good == .int(7))
        do { _ = try await bad; Issue.record("no error") } catch { #expect(error as? ViyError == ViyError(.badRequest, "no")) }
    }

    @Test func whoIsLoggedInIsAskedOfTheRootPart() async throws {
        for (can, answer, expected) in [([.session], .object(["locked": .bool(false)]), false), ([.session], .object(["user": .string("u"), "locked": .bool(true)]), true), ([], .null, nil), ([.session], .string("macOS does not tell"), nil)] as [([Capability], JSONValue, Bool?)] {
            let hub = GuestHub(log: log)
            #expect(await hub.loggedIn() == nil)
            let guest = try connect(hub, Hello(role: .root, version: "1", capabilities: can))
            #expect(try guest.receiveMessage() == .welcome(Welcome()))
            #expect(await eventually { hub.parts[.root] != nil })
            Thread.detachNewThread { if case .request(let r)? = try? guest.receiveMessage() { try? guest.send(.response(answer.string.map { Response(id: r.id, error: ViyError(.internalError, $0)) } ?? Response(id: r.id, result: r.method == "session.get" ? answer : .null))) } }
            #expect(await hub.loggedIn() == expected)
            guest.shutdown()
        }
        let hub = GuestHub(log: log), guest = try connect(hub, Hello(role: .session, version: "1"))
        #expect(await eventually { hub.parts[.session] != nil })
        #expect(await hub.loggedIn() == true)
        guest.shutdown()
    }

    @Test func silentGuestTimesOutAndLostOneFailsAtOnce() async throws {
        let hub = GuestHub(log: log)
        let guest = try connect(hub, Hello(role: .session, version: "1"))
        #expect(await eventually { hub.parts[.session] != nil })
        await #expect { try await hub.call(.session, "x", timeout: 0.05) } throws: { ($0 as? ViyError)?.code == .timeout && ($0 as? ViyError)?.hint == GuestConnection.frozen }
        async let pending = hub.call(.session, "y", timeout: 30)
        try await Task.sleep(for: .milliseconds(30)); guest.shutdown()
        do { _ = try await pending; Issue.record("no error") } catch { #expect(error as? ViyError == GuestConnection.gone) }
        #expect(await eventually { hub.parts.isEmpty && types() == [.guestConnected, .guestDisconnected] })
    }

    @Test func reconnectingLeavesAGapAndTheOldLinkIsIgnored() async throws {
        let hub = GuestHub(log: log)
        let first = try connect(hub, Hello(role: .session, version: "1"))
        #expect(await eventually { hub.parts[.session]?.hello.version == "1" })
        let second = try connect(hub, Hello(role: .session, version: "2"))
        #expect(await eventually { hub.parts[.session]?.hello.version == "2" })
        try? first.send(.event(GuestEvent(.appLaunched, source: .workspace)))
        try second.send(.event(GuestEvent(.appActivated, source: .workspace)))
        #expect(await eventually { types().last == .appActivated })
        #expect(types() == [.guestConnected, .guestConnected, .eventsGap, .appActivated])
    }

    @Test func wrongGuestsAreRefused() async throws {
        let hub = GuestHub(log: log)
        let old = try connect(hub, Hello(role: .session, version: "0", proto: 9))
        guard case .response(let r)? = try old.receiveMessage() else { Issue.record("no answer"); return }
        #expect(r.error?.code == .toolsOutdated && r.error?.hint?.contains("tools update") == true)
        let client = try connect(hub, Hello(role: .client, version: "1"))
        guard case .response(let c)? = try client.receiveMessage() else { Issue.record("no answer"); return }
        #expect(c.error?.code == .badRequest)
        #expect(hub.parts.isEmpty)
    }

    @Test func hangingUpEndsTheLinksOfBothParts() async throws {
        let hub = GuestHub(log: log)
        let guests = try [PeerRole.root, .session].map { try connect(hub, Hello(role: $0, version: "1")) }
        #expect(await eventually { hub.parts.count == 2 })
        await hub.hangUp()
        #expect(hub.parts.isEmpty)
        for g in guests {
            #expect(try g.receiveMessage() == .welcome(Welcome()))
            #expect(try g.receiveMessage() == nil)
        }
        // They may call in again, as after a save that failed.
        let again = try connect(hub, Hello(role: .root, version: "2"))
        #expect(await eventually { hub.parts[.root]?.hello.version == "2" })
        again.shutdown()
    }

    /// The guest's side of a connection that the hub dials: answers for the part that it is asked for, or as `role`.
    nonisolated private static func door(_ socket: FrameSocket, as role: PeerRole? = nil, version: String = "real") {
        Thread.detachNewThread {
            guard let wanted = DialedLink.asked((try? socket.receiveMessage()) ?? nil) else { return }
            try? socket.send(.hello(Hello(role: role ?? wanted, version: version, capabilities: [.dialed])))
            while (try? socket.receiveMessage()) ?? nil != nil {}
        }
    }
    nonisolated private static func today(_ role: PeerRole, port: UInt32? = 700) -> Hello { var h = Hello(role: role, version: "fake", capabilities: [.dialed]); h.port = port; return h }
    private func refusal(_ s: FrameSocket) throws -> ViyError.Code? { guard case .response(let r)? = try s.receiveMessage() else { return nil }; return r.error?.code }

    @Test func aCallOnlyMakesTheHubDial() async throws {
        let hub = GuestHub(log: log), first = Flag()
        hub.onProven = { first.set() }
        hub.dial { _, done in let (host, guest) = socketPair(); Self.door(guest); done(host) }
        // Whoever calls gets nothing, whatever it says of itself.
        for role in [PeerRole.root, .session] {
            let caller = try connect(hub, Self.today(role))
            #expect(try refusal(caller) == .linkDialed)
            #expect(try caller.receiveMessage() == nil)
            #expect(await eventually { hub.parts[role]?.hello.version == "real" && hub.parts[role]?.proven == true })
        }
        #expect(first.isSet)
        // From now on an old link is not taken either, and does not push the real one off.
        let old = try connect(hub, Hello(role: .session, version: "old"))
        #expect(try refusal(old) == .toolsOutdated)
        // Other ports are not for root alone.
        for port: UInt32? in [nil, 22, 5000] { #expect(try refusal(connect(hub, Self.today(.session, port: port))) == .toolsOutdated) }
        #expect(hub.parts[.session]?.hello.version == "real")
    }

    @Test func olderGuestToolsStillWorkUntilOthersHaveProvenThemselves() async throws {
        let hub = GuestHub(log: log)
        hub.dial { _, done in let (host, guest) = socketPair(); Self.door(guest); done(host) }
        let old = try connect(hub, Hello(role: .session, version: "old"))
        #expect(await eventually { hub.parts[.session]?.proven == false })
        _ = try connect(hub, Self.today(.root))
        #expect(await eventually { hub.parts[.root]?.proven == true && hub.parts[.session] == nil })
        #expect(try old.receiveMessage() == .welcome(Welcome()))
        #expect(try old.receiveMessage() == nil)
        // The runner after a restart knows it from viy.json.
        #expect(try refusal(connect(GuestHub(log: log, proven: true), Hello(role: .root, version: "old"))) == .toolsOutdated)
    }

    @Test func aDialedLinkIsOnlyForThePartThatWasAskedFor() async throws {
        let hub = GuestHub(log: log)
        var dials = 0
        hub.dial { _, done in dials += 1; let (host, guest) = socketPair(); Self.door(guest, as: .session); done(host) }
        _ = try connect(hub, Self.today(.root))
        #expect(await eventually { dials == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(hub.parts.isEmpty)
    }

    @Test func aCallDuringADialIsNotLost() async throws {
        let hub = GuestHub(log: log)
        var dials: [(FrameSocket?) -> Void] = []
        hub.dial { _, done in dials.append { done($0) } }
        for _ in 0..<3 { #expect(try refusal(connect(hub, Self.today(.root))) == .linkDialed) }
        #expect(await eventually { dials.count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(dials.count == 1, "one at a time")
        dials[0](nil)
        #expect(await eventually { dials.count == 2 })
        let (host, guest) = socketPair(); Self.door(guest); dials[1](host)
        #expect(await eventually { hub.parts[.root]?.proven == true })
    }

    /// Any program in the VM can make the hub dial. If macOS never told how that ended, the part itself would get no link any more.
    @Test func aDialWithoutAnAnswerDoesNotHoldUpTheNextOne() async throws {
        let hub = GuestHub(log: log, dialTimeout: 0.1)
        var dials: [(FrameSocket?) -> Void] = []
        hub.dial { _, done in dials.append { done($0) } }
        _ = try connect(hub, Self.today(.session, port: 700))
        #expect(await eventually { dials.count == 1 })
        _ = try connect(hub, Self.today(.session, port: 701))
        #expect(await eventually { dials.count == 2 })
        let (host, guest) = socketPair(); Self.door(guest); dials[1](host)
        #expect(await eventually { hub.parts[.session]?.proven == true })
        // The first one answers after all: too late, and it changes nothing.
        let (late, other) = socketPair(); dials[0](late)
        #expect(try other.receiveMessage() == nil)
        #expect(hub.parts[.session]?.hello.version == "real" && dials.count == 2)
    }

    @Test(arguments: [(Int32(0), true), (1, false)]) func theNetworkIsWaitedForInTheGuest(_ status: Int32, _ there: Bool) async throws {
        let hub = GuestHub(log: log)
        // The part that can do it calls in later than the question comes.
        let answer = Task {
            try await Task.sleep(for: .milliseconds(60))
            let guest = try connect(hub, Hello(role: .root, version: "1"))
            Thread.detachNewThread {
                _ = try? guest.receiveMessage()
                guard case .request(let r)? = try? guest.receiveMessage(), r.method == "exec.run", let e: ExecRequest = try? r.params.decode(),
                      e.command == ["/bin/zsh", "-fc", NetworkBack.script, "zsh", "7"] else { return guest.shutdown() }
                try? guest.send(.response(Response(id: r.id, result: JSONValue(encoding: ExecResult(status: status, output: "", errors: "")))))
            }
        }
        #expect(try await NetworkBack(guest: hub, seconds: 7).wait() == there)
        try await answer.value
    }

    @Test func withoutGuestToolsNobodyWaitsForTheNetwork() async {
        await #expect(throws: GuestConnection.gone) { try await NetworkBack(guest: GuestHub(log: log), forTools: 0.05).wait() }
    }

    @Test func rulesThatLetNothingThroughAreNotWaitedFor() {
        var offline = NetworkRules(), lost = NetworkRules(), slow = NetworkRules()
        offline.offline = true; lost.loss = 100; slow.delay = 900; slow.loss = 40
        #expect([nil, NetworkRules(), slow].allSatisfy(NetworkBack.canCome) && ![offline, lost].contains(where: NetworkBack.canCome))
    }

    @Test func pingsAndDropsASilentLink() async throws {
        let (host, guest) = socketPair()
        let closed = Flag()
        GuestConnection.serve(host, ping: 0.03, timeout: 0.2, .init(opened: { _ in }, event: { _, _ in }, closed: { _ in closed.set() }))
        try guest.send(.hello(Hello(role: .root, version: "1")))
        #expect(try guest.receiveMessage() == .welcome(Welcome()))
        for _ in 0..<12 { #expect(try guest.receiveMessage() == .ping); try guest.send(.pong) }
        #expect(!closed.isSet)
        #expect(await eventually { closed.isSet })
    }
}
