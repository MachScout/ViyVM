import Foundation
import Testing
import ViyProtocol
@testable import ViyCore
@testable import ViyRunner

@Suite @MainActor struct AddressTests {
    private let mac = "6a:4e:02:30:cc:0b", file = FileManager.default.temporaryDirectory.appending(path: "viy-leases-\(UUID().uuidString)")
    nonisolated private static let card = """
    lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
    \tinet 127.0.0.1 netmask 0xff000000
    en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
    \tether 6a:4e:02:30:cc:0b
    \tinet6 fe80::1%en0 prefixlen 64 secured scopeid 0x4
    \tinet 192.168.64.7 netmask 0xffffff00 broadcast 192.168.64.255
    \tstatus: active
    utun0: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1380
    \tinet 10.8.0.2 --> 10.8.0.1 netmask 0xffffffff
    """
    private func lease(_ ip: String, _ card: String, _ until: String) -> String { "{\n\tname=v\n\tip_address=\(ip)\n\thw_address=1,\(card)\n\tidentifier=1,\(card)\n\tlease=0x\(until)\n}\n" }
    private func write(_ leases: String...) throws { try Data(leases.joined().utf8).write(to: file) }

    @Test func onlyTheCardOfTheVMCounts() {
        #expect(AddressFinder.address(in: Self.card, mac: mac) == "192.168.64.7" && AddressFinder.address(in: Self.card, mac: mac.uppercased()) == "192.168.64.7")
        #expect(AddressFinder.address(in: Self.card, mac: "6a:4e:02:30:cc:0c") == nil)
        // What macOS makes up without an answer.
        #expect(AddressFinder.address(in: Self.card.replacing("192.168.64.7", with: "169.254.3.4"), mac: mac) == nil)
        #expect(AddressFinder.address(in: Self.card.replacing("\tinet 192.168.64.7 netmask 0xffffff00 broadcast 192.168.64.255\n", with: ""), mac: mac) == nil, "not the one of the tunnel")
    }

    @Test func leasesHaveNoZerosInFront() {
        let text = lease("192.168.64.9", "6a:4e:2:30:cc:b", "6b33c713") + lease("192.168.64.8", "6a:4e:2:30:cc:c", "6b33c714") + "{\n\tbroken"
        #expect(Leases.entries(mac, in: text) == [.init(ip: "192.168.64.9", until: 0x6b33c713)])
    }

    @Test func anOldLeaseIsNoAddress() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        try write(lease("192.168.64.9", "6a:4e:2:30:cc:b", "f0000010"), lease("192.168.64.5", "6a:4e:2:30:cc:b", "f0000008"))
        let f = AddressFinder(guest: GuestHub(log: EventLog()), mac: mac, leases: Leases(file: file))
        await #expect { try await f.find() } throws: { ($0 as? ViyError)?.code == .addressUnknown }
        // The same address again, for longer: given since the start.
        try write(lease("192.168.64.9", "6a:4e:2:30:cc:b", "f0000010"), lease("192.168.64.5", "6a:4e:2:30:cc:b", "f0000020"))
        #expect(try await f.find() == VMAddress(ip: "192.168.64.5", source: .leases))
    }

    @Test func aLeaseThatRanOutIsNoAddress() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let f = AddressFinder(guest: GuestHub(log: EventLog()), mac: mac, leases: Leases(file: file))
        try write(lease("192.168.64.9", "6a:4e:2:30:cc:b", String(Int(Date().timeIntervalSince1970) - 5, radix: 16)))
        await #expect { try await f.find() } throws: { ($0 as? ViyError)?.code == .addressUnknown }
    }

    @Test func aListThatCouldNotBeReadMakesNothingNew() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        // A folder can't be read as a file.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let f = AddressFinder(guest: GuestHub(log: EventLog()), mac: mac, leases: Leases(file: file))
        try FileManager.default.removeItem(at: file)
        try write(lease("192.168.64.9", "6a:4e:2:30:cc:b", "f0000010"))
        await #expect { try await f.find() } throws: { ($0 as? ViyError)?.code == .addressUnknown }
    }

    @Test(arguments: [("192.168.64.7", true), ("10.0.0.1", true), ("0.0.0.0", false), ("127.0.0.1", false), ("169.254.1.1", false), ("224.0.0.1", false), ("255.255.255.255", false), ("fe80::1", false), ("1.2.3", false), ("1.2.3.4;ls", false), ("", false)])
    func onlyRealAddressesCount(_ ip: String, _ good: Bool) {
        #expect(AddressFinder.isUsable(ip[...]) == good)
        #expect(Leases.entries(mac, in: lease(ip, mac, "f0000010")).isEmpty == !good)
        #expect((AddressFinder.address(in: "en0: x\n\tether \(mac)\n\tinet \(ip) netmask", mac: mac) == ip) == good)
    }

    /// The address from before the pause stays unknown until the router answers, however often that fails.
    @Test func afterASavedStateTheRouterHasToAnswerFirst() async throws {
        let hub = GuestHub(log: EventLog()), f = AddressFinder(guest: hub, mac: mac, leases: Leases(file: file)), router = Flag()
        f.confirmed = false
        let (host, guest) = socketPair()
        hub.serve(host)
        try guest.send(.hello(Hello(role: .root, version: "1", capabilities: [.exec, .asRoot])))
        Thread.detachNewThread {
            _ = try? guest.receiveMessage()
            while let m = try? guest.receiveMessage() {
                guard case .request(let r) = m, let e: ExecRequest = try? r.params.decode() else { continue }
                #expect(e.root == true, "there may be no user yet")
                let card = e.command == ["/sbin/ifconfig"]
                try? guest.send(.response(Response(id: r.id, result: JSONValue(encoding: ExecResult(status: card || router.isSet ? 0 : 1, output: card ? Self.card : "", errors: "")))))
            }
        }
        await hub.wait(for: .root)
        for _ in 0..<2 { await #expect { try await f.find() } throws: { ($0 as? ViyError)?.message.contains("not back yet") == true } }
        router.set()
        #expect(try await f.find().ip == "192.168.64.7")
    }

    /// Answers `ifconfig` as the guest tools do.
    private func tools(_ hub: GuestHub, _ result: ExecResult?, root: Bool) async throws {
        let (host, guest) = socketPair()
        hub.serve(host)
        try guest.send(.hello(Hello(role: .root, version: "1", capabilities: root ? [.exec, .asRoot] : [.exec])))
        Thread.detachNewThread {
            _ = try? guest.receiveMessage()
            while let m = try? guest.receiveMessage() {
                guard case .request(let r) = m, let e: ExecRequest = try? r.params.decode() else { continue }
                #expect(e.command == ["/sbin/ifconfig"] && e.root == (root ? true : nil))
                if let result { try? guest.send(.response(Response(id: r.id, result: JSONValue(encoding: result)))) } else { try? guest.send(.response(Response(id: r.id, error: ViyError(.guestNotConnected, "Nobody is logged in.")))) }
            }
        }
        await hub.wait(for: .root)
    }

    @Test(arguments: [true, false]) func theGuestToolsComeBeforeTheLeases(_ root: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let hub = GuestHub(log: EventLog()), f = AddressFinder(guest: hub, mac: mac, leases: Leases(file: file))
        try write(lease("192.168.64.9", "6a:4e:2:30:cc:b", "f0000010"))
        try await tools(hub, ExecResult(status: 0, output: Self.card, errors: ""), root: root)
        #expect(try await f.find() == VMAddress(ip: "192.168.64.7", source: .guestTools))
    }

    @Test func whatTheGuestDoesNotHaveIsNotTakenFromTheLeases() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let hub = GuestHub(log: EventLog()), f = AddressFinder(guest: hub, mac: mac, leases: Leases(file: file))
        try write(lease("192.168.64.9", "6a:4e:2:30:cc:b", "f0000010"))
        try await tools(hub, ExecResult(status: 0, output: "lo0: flags\n\tinet 127.0.0.1\n", errors: ""), root: true)
        await #expect { try await f.find() } throws: { ($0 as? ViyError)?.message.contains("no address yet") == true }
    }

    @Test func toolsThatCannotTellLeaveItToTheLeases() async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let hub = GuestHub(log: EventLog()), f = AddressFinder(guest: hub, mac: mac, leases: Leases(file: file))
        try write(lease("192.168.64.9", "6a:4e:2:30:cc:b", "f0000010"))
        try await tools(hub, nil, root: false)
        #expect(try await f.find().source == .leases)
    }

    @Test func aPauseEndsTheWaiting() async throws {
        // Before it is looked for once more, and while it is.
        for pausing in [false, true] {
            var state = VMState.running, asked = 0
            await #expect {
                try await AddressMethods.until(.now + .seconds(5)) {
                    try await AddressMethods.known({ state }) { asked += 1; state = .paused; if pausing { return VMAddress(ip: "1.2.3.4", source: .leases) }; throw AddressFinder.unknown("not yet") }
                }
            } throws: { ($0 as? ViyError)?.code == .vmPaused }
            #expect(asked == 1)
        }
    }

    @Test func waitingEndsWithTheAddressOrTheReason() async throws {
        var asked = 0
        let a = try await AddressMethods.until(.now + .seconds(5)) { asked += 1; if asked < 3 { throw AddressFinder.unknown("not yet") }; return VMAddress(ip: "1.2.3.4", source: .guestTools) }
        #expect(a.ip == "1.2.3.4" && asked == 3)
        await #expect { try await AddressMethods.until(.now) { throw AddressFinder.unknown("not yet") } } throws: { ($0 as? ViyError)?.code == .addressUnknown }
        // None is begun after the time.
        asked = 0
        await #expect(throws: ViyError.self) { try await AddressMethods.until(.now + .milliseconds(100)) { asked += 1; throw AddressFinder.unknown("not yet") } }
        #expect(asked == 1)
        for wait in [1e30, -1, .nan, .infinity, 601] { #expect(throws: ViyError.self) { try AddressRequest(wait: wait).check() } }
        try AddressRequest(wait: 600).check(); try AddressRequest().check()
        // No waiting for what will not come.
        asked = 0
        await #expect { try await AddressMethods.until(.now + .seconds(5)) { asked += 1; throw ViyError(.badRequest, "off") } } throws: { ($0 as? ViyError)?.code == .badRequest }
        #expect(asked == 1)
    }
}
