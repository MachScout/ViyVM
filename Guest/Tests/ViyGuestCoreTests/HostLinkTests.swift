import Foundation
import Testing
import ViyProtocol
@testable import ViyGuestCore

private func pair() -> (host: FrameSocket, guest: Int32) {
    var fds: [Int32] = [0, 0]
    precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
    return (FrameSocket(fd: fds[0]), fds[1])
}

@Suite struct HostLinkTests {
    private func link(_ guest: Int32, timeout: Double = 5, _ handlers: [String: HostLink.Handler] = [:]) -> HostLink {
        HostLink(hello: { Hello(role: .root, version: "t") }, handlers: handlers, timeout: timeout, connect: { guest })
    }

    private func welcome(_ host: FrameSocket) throws {
        guard case .hello(let h)? = try host.receiveMessage() else { Issue.record("no hello"); return }
        #expect(h.role == .root)
        try host.send(.welcome(Welcome()))
    }

    @Test func answersRequestsWhileOneIsSlow() throws {
        let (host, guest) = pair(), others = DispatchSemaphore(value: 0)
        // It ends when the others are answered, and not after some time: a busy Mac may need longer for them.
        let l = link(guest, ["echo": { $0 }, "slow": { _ in _ = others.wait(timeout: .now() + 20); return .null }, "fail": { _ in throw ViyError(.timeout, "t") },
                             "huge": { _ in .string(String(repeating: "x", count: Frame.maxJSON)) }])
        Thread.detachNewThread { l.serveOnce() }
        try welcome(host)
        for (i, m) in ["slow", "echo", "fail", "none", "huge"].enumerated() { try host.send(.request(Request(id: UInt64(i), method: m, params: .int(5)))) }
        try host.send(.ping)
        var got: [UInt64: Response] = [:], pong = false, order: [UInt64] = []
        while got.count < 5 {
            if got.count == 4, pong { others.signal() }
            switch try host.receiveMessage() {
            case .response(let r)?: got[r.id] = r; order.append(r.id)
            case .pong?: pong = true
            default: Issue.record("unexpected"); return
            }
        }
        #expect(pong && order.last == 0)
        #expect(got[1]?.result == .int(5) && got[2]?.error?.code == .timeout && got[3]?.error?.code == .badRequest && got[4]?.error?.code == .internalError)
    }

    @Test func eventsKeepTheirOrder() async throws {
        let (host, guest) = pair(), l = link(guest)
        l.send(GuestEvent(.appLaunched, source: .workspace, details: "before the link"))
        Thread.detachNewThread { l.serveOnce() }
        try welcome(host)
        try await Task.sleep(for: .milliseconds(50))
        for i in 0..<50 { l.send(GuestEvent(.appLaunched, source: .workspace, details: "\(i)")) }
        for i in 0..<50 { #expect(try host.receiveMessage() == .event(GuestEvent(.appLaunched, source: .workspace, details: "\(i)"))) }
    }

    @Test func aSilentOrBrokenHostEndsTheLink() throws {
        let (host, guest) = pair(), l = link(guest, timeout: 0.1)
        let start = Date()
        Thread.detachNewThread { try? self.welcome(host) }
        l.serveOnce()
        #expect(Date().timeIntervalSince(start) < 2)

        let (host2, guest2) = pair(), l2 = link(guest2)
        // Half a frame, then the end.
        Thread.detachNewThread { try? self.welcome(host2); try? host2.send([.json(Data(repeating: 1, count: 10))]); host2.shutdown() }
        l2.serveOnce()
    }

    @Test func dialsAgainUntilTheHostIsThere() throws {
        let (host, guest) = pair()
        let tries = Counter()
        let l = HostLink(hello: { Hello(role: .root, version: "t") }, handlers: [:], retry: 0.01...0.02, connect: { tries.next() < 4 ? nil : tries.count == 4 ? guest : nil })
        l.start()
        try welcome(host)
        #expect(tries.count == 4)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
    var count: Int { lock.lock(); defer { lock.unlock() }; return n }
}
