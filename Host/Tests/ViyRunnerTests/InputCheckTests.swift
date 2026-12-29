import Foundation
import Synchronization
import Testing
import ViyProtocol
@testable import ViyRunner

/// macOS in a VM whose service for mouse and keyboard may stand still.
private final class MadeUpGuest: Sendable {
    struct State { var x = 10.0, y = 10.0, works: Bool, last: [Double] = [], moves = 0, restarts = 0, links: [FrameSocket] = [] }
    let state: Mutex<State>
    /// Whether a start of the service anew helps, what macOS says when it refuses it, whether the guest tools know where the pointer is, and how many of the first moves get lost.
    let helps: Bool, refusal: String?, tells: Bool, lost: Int

    init(works: Bool, helps: Bool = true, refusal: String? = nil, tells: Bool = true, lost: Int = 0) {
        state = Mutex(State(works: works)); self.helps = helps; self.refusal = refusal; self.tells = tells; self.lost = lost
    }

    /// As observed: a move to where the one before it went is not sent on, also when that one was lost.
    func move(_ x: Double, _ y: Double) {
        state.withLock { s in
            s.moves += 1
            defer { s.last = [x, y] }
            if s.works, s.moves > lost, s.last != [x, y] { s.x = x; s.y = y }
        }
    }

    private func answer(_ r: Request) throws -> JSONValue {
        switch r.method {
        case "pointer.get" where tells: return try state.withLock { try JSONValue(encoding: PointerPlace(x: $0.x, y: $0.y)) }
        case "exec.run":
            let e: ExecRequest = try r.params.decode()
            guard e.command == InputCheck.restart, e.root == true else { throw ViyError(.badRequest, "\(e)") }
            state.withLock { $0.restarts += 1; if helps, refusal == nil { $0.works = true } }
            return try JSONValue(encoding: ExecResult(status: refusal == nil ? 0 : 150, output: "", errors: refusal ?? ""))
        default: throw ViyError(.badRequest, r.method)
        }
    }

    func goAway() { state.withLock { $0.links.forEach { $0.shutdown() } } }

    func serve(_ link: FrameSocket) {
        state.withLock { $0.links.append(link) }
        Thread.detachNewThread { [self] in
            while let m = try? link.receiveMessage() {
                guard case .request(let r) = m else { continue }
                let a: Response
                do { a = Response(id: r.id, result: try answer(r)) } catch { a = Response(id: r.id, error: error as? ViyError ?? ViyError(.internalError, "\(error)")) }
                try? link.send(.response(a))
            }
        }
    }
}

@Suite @MainActor struct InputCheckTests {
    /// Both parts of the guest tools of one VM. Few tries only where they have to run out.
    private func check(_ guest: MadeUpGuest, tries: Int = 50, move: ((Double, Double) throws -> Void)? = nil) async throws -> InputCheck.Answer {
        let hub = GuestHub(log: EventLog(run: "r"))
        for role in [PeerRole.root, .session] {
            let (host, link) = socketPair()
            hub.serve(host)
            try link.send(.hello(Hello(role: role, version: "1")))
            guest.serve(link)
        }
        #expect(await eventually { hub.parts.count == 2 })
        let answer = try await InputCheck(session: #require(hub.parts[.session]), guest: hub, tries: tries) { x, y in if let move { try move(x, y) } else { guest.move(x, y) } }.run()
        await hub.hangUp()
        return answer
    }

    @Test func aPointerThatFollowsIsPutBack() async throws {
        let guest = MadeUpGuest(works: true)
        #expect(try await check(guest) == .arrives)
        #expect(guest.state.withLock { $0.x == 10 && $0.y == 10 && $0.moves == 2 && $0.restarts == 0 })
    }

    @Test func aFirstMoveThatGetsLostIsNoReasonToStartAnything() async throws {
        let guest = MadeUpGuest(works: true, lost: 1)
        #expect(try await check(guest) == .arrives)
        #expect(guest.state.withLock { $0.x == 10 && $0.moves == 3 && $0.restarts == 0 })
    }

    @Test func aServiceThatStandsStillIsStartedAnew() async throws {
        let guest = MadeUpGuest(works: false)
        #expect(try await check(guest, tries: 8) == .repaired)
        #expect(guest.state.withLock { $0.x == 10 && $0.restarts == 1 })
    }

    @Test func whereThisDoesNotHelpItIsTold() async throws {
        let guest = MadeUpGuest(works: false, helps: false)
        #expect(try await check(guest, tries: 2) == .lost(nil))
        #expect(guest.state.withLock { $0.restarts == 1 })
    }

    /// As System Integrity Protection does with `launchctl kickstart -k`: nobody may say then that the service was started anew.
    @Test func aRefusalIsToldWithItsReason() async throws {
        #expect(try await check(MadeUpGuest(works: false, refusal: "Operation not permitted\n"), tries: 2) == .lost("Operation not permitted"))
    }

    /// The service is killed by its whole path, so that no other process goes with it, and nothing asks launchd for what macOS 14 and later refuse.
    @Test func whatIsKilledIsTheServiceAlone() throws {
        let line = try #require(InputCheck.restart.last)
        #expect(line.contains("pkill -9 -f '^/usr/libexec/AppleVirtualPlatformHIDBridge'") && !line.contains("kickstart -k"))
    }

    @Test func olderGuestToolsTellNothingAndNothingIsMoved() async throws {
        let guest = MadeUpGuest(works: false, tells: false)
        #expect(try await check(guest) == .unknown)
        #expect(guest.state.withLock { $0.moves == 0 && $0.restarts == 0 })
    }

    @Test func guestToolsThatGoAwayMeanwhileTellNothing() async throws {
        let guest = MadeUpGuest(works: false)
        #expect(try await check(guest) { _, _ in guest.goAway() } == .unknown)
        #expect(guest.state.withLock { $0.restarts == 0 })
    }

    @Test func aPersonAtTheMouseIsNotDisturbed() async throws {
        let guest = MadeUpGuest(works: true)
        #expect(try await check(guest) { _, _ in throw Control.refusal } == .unknown)
        #expect(guest.state.withLock { $0.x == 10 && $0.restarts == 0 })
    }
}
