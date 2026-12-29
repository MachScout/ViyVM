import Foundation
import Testing
import ViyProtocol
@testable import ViyGuestCore

private func pair() -> (FrameSocket, Int32) {
    var fds: [Int32] = [0, 0]
    precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
    return (FrameSocket(fd: fds[0]), fds[1])
}

@Suite struct DialedLinkTests {
    /// What a runner does that dials: refuses the call, then greets on a connection of its own.
    @Test func theLinkIsTheOneThatTheHostDialed() throws {
        let (bell, called) = pair(), (host, dialed) = pair(), inbox = LinkInbox(onOpen: { 700 })
        let l = HostLink(hello: { Hello(role: .root, version: "t", capabilities: [.dialed]) }, handlers: ["echo": { $0 }], inbox: inbox, connect: { called })
        Thread.detachNewThread { l.serveOnce() }
        guard case .hello(let call)? = try bell.receiveMessage() else { Issue.record("no hello"); return }
        #expect(call.port == 700 && inbox.put(dialed))
        try bell.send(.response(Response(id: 0, error: DialedLink.comesBack)))
        guard case .hello(let h)? = try host.receiveMessage() else { Issue.record("no hello on the dialed one"); return }
        #expect(h.role == .root)
        try host.send(.welcome(Welcome()))
        try host.send(.request(Request(id: 4, method: "echo", params: .int(5))))
        #expect(try host.receiveMessage() == .response(Response(id: 4, result: .int(5))))
        // With a link nobody waits for another one.
        let (extra, other) = pair()
        #expect(!inbox.put(other))
        #expect(try extra.receiveMessage() == nil)
    }

    @Test func anOlderHostTakesTheCall() throws {
        let (host, called) = pair()
        let l = HostLink(hello: { Hello(role: .root, version: "t", capabilities: [.dialed]) }, handlers: ["echo": { $0 }], inbox: LinkInbox(onOpen: { nil }), connect: { called })
        Thread.detachNewThread { l.serveOnce() }
        guard case .hello? = try host.receiveMessage() else { Issue.record("no hello"); return }
        try host.send(.welcome(Welcome()))
        try host.send(.request(Request(id: 1, method: "echo", params: .int(2))))
        #expect(try host.receiveMessage() == .response(Response(id: 1, result: .int(2))))
    }

    @Test func aHostThatDoesNotDialIsGivenUp() throws {
        let (bell, called) = pair(), start = Date()
        let l = HostLink(hello: { Hello(role: .root, version: "t") }, handlers: [:], inbox: LinkInbox(onOpen: { nil }), timeout: 0.1, connect: { called })
        try bell.send(.response(Response(id: 0, error: DialedLink.comesBack)))
        l.serveOnce()
        #expect(Date().timeIntervalSince(start) < 3)
    }

    @Test func aDoorIsForOnePart() throws {
        let door = LinkDoor(.root), got = Got()
        door.onLink { got.fd = $0 }
        let (host, guest) = pair()
        try host.send(DialedLink.ask(for: .root))
        #expect(door.take(guest) && got.fd == guest)
        Darwin.close(guest)
        for m in [Message.ping, DialedLink.ask(for: .client), DialedLink.ask(for: .session)] {
            let (h, g) = pair()
            try h.send(m)
            #expect(!door.take(g))
            #expect(try h.receiveMessage() == nil)
        }
    }
    private final class Got: @unchecked Sendable { var fd: Int32 = -1 }

    @Test func theDoorShutsWithTheWaiting() {
        let shut = Counter(), inbox = LinkInbox(onOpen: { 701 }, onShut: { _ = shut.next() })
        #expect(inbox.open() == 701)
        inbox.shut(); inbox.shut()
        #expect(shut.count == 1)
    }

    @Test func onlyTheHostMayDial() {
        var a = sockaddr_vm(); a.svm_family = sa_family_t(AF_VSOCK)
        let whole = socklen_t(MemoryLayout<sockaddr_vm>.size)
        a.svm_cid = 2
        #expect(LinkDoor.isHost(a, whole) && !LinkDoor.isHost(a, 4))
        for cid: UInt32 in [0, 1, 3, .max] { a.svm_cid = cid; #expect(!LinkDoor.isHost(a, whole)) }
    }
}
