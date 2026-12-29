import Foundation

/// How a guest link proves whom it belongs to. The guest tools dial the runner, but only to say that they are there and at which port the
/// daemon waits. macOS gives such a port to nobody but root. The runner dials it and says which part it wants; for the session the daemon passes the connection on.
/// From there on it is the usual link: `hello`, `welcome`, requests.
public enum DialedLink {
    /// Seen on macOS 13.6 to 27.3.1: without root a program can't listen at a vsock port below 1024.
    /// Several, because a port stays taken as long as a link that came through it. The daemon listens only while a part waits for the runner: on
    /// macOS 27.3.1 the kernel of the VM panics when a program without root dials such a port of its own VM and somebody listens there.
    public static let ports: ClosedRange<UInt32> = 700...731
    static let method = "link.open"

    /// The first message of the runner, before the `hello` of the guest.
    public static func ask(for role: PeerRole) -> Message { .request(Request(id: 0, method: method, params: .string(role.rawValue))) }
    public static func asked(_ m: Message?) -> PeerRole? {
        guard case .request(let r)? = m, r.method == method else { return nil }
        return r.params.string.flatMap(PeerRole.init).flatMap { $0 == .client ? nil : $0 }
    }

    /// The runner's answer to a guest that can be dialed.
    public static let comesBack = ViyError(.linkDialed, "The runner dials the guest itself.")
}

extension Capability {
    /// Can be dialed at the `port` in its `hello`.
    public static let dialed = Capability(rawValue: "link.dialed.v1")
}

extension ViyError.Code {
    public static let linkDialed = Self(rawValue: "link_dialed")
}
