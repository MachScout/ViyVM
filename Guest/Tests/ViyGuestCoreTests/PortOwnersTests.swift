import Foundation
import Testing
@testable import ViyGuestCore
import ViyProtocol

@Suite struct PortOwnersTests {
    @Test(arguments: [(SOCK_STREAM, "tcp"), (SOCK_DGRAM, "udp")]) func ownSocketIsFound(_ type: Int32, _ proto: String) throws {
        let fd = socket(AF_INET, type, 0)
        defer { close(fd) }
        var a = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
        withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(fd, $0, n); getsockname(fd, $0, &n) } }
        let port = PortOwner.Port(proto: proto, port: Int(a.sin_port.byteSwapped))
        let found = PortOwners.find([port, .init(proto: proto, port: 1)]) { "" }
        #expect(found.map(\.port) == [port] && found.first?.app.pid == getpid())
    }

    /// As nettop of 13.6 and 27.3.1 printed it.
    @Test func nettopIsRead() {
        let text = ",state,\napsd.108,,\ntcp4 192.168.64.22:61658<->17.57.146.29:5223,Established,\ncom.apple.WebKi.784,,\nudp4 *:5353<->*:*,,\ntcp6 fd00::2.50001<->2606::1.443,Established,\ntcp4 *:*<->*:*,Listen,\nparsecd.475,,\nquic4 192.168.64.34:63934<->13.48.117.240:443,,\n"
        #expect(PortOwners.parse(text) == [.init(proto: "tcp", port: 61658): 108, .init(proto: "udp", port: 5353): 784, .init(proto: "tcp", port: 50001): 784, .init(proto: "udp", port: 63934): 475])
        let own = PortOwners.find([.init(proto: "tcp", port: 7)]) { "me.\(getpid()),,\ntcp4 1.2.3.4:7<->1.2.3.5:9,," }
        #expect(own.first?.app.pid == getpid())
    }
}
