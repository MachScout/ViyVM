import Foundation

public let protocolVersion = 1

public enum PeerRole: String, Codable, Sendable {
    /// `ViyGuestTools.app` in the user's session.
    case session
    /// `viy-guest-daemon`.
    case root
    /// MCP server or CLI.
    case client
}

public struct Capability: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let windows = Capability(rawValue: "windows.v1")
    public static let events = Capability(rawValue: "events.sls.v1")
    public static let accessibility = Capability(rawValue: "ax.v1")
    public static let exec = Capability(rawValue: "exec.v1")
    public static let files = Capability(rawValue: "files.v1")
    public static let power = Capability(rawValue: "power.v1")
    public static let tools = Capability(rawValue: "tools.v1")
    public static let session = Capability(rawValue: "session.v1")
    /// Elements and windows have `identifier`, and `elements.get` knows `app` and `identified`.
    public static let identifiers = Capability(rawValue: "ax.identifiers.v1")
    /// `root` in `exec.run` and `exec.start`.
    public static let asRoot = Capability(rawValue: "exec.root.v1")
    /// `pasteboard.put` and `pasteboard.restore`.
    public static let pasteboard = Capability(rawValue: "pasteboard.v1")
    /// `exec.start` and `exec.look`: commands in the background.
    public static let background = Capability(rawValue: "exec.background.v1")
    /// Full Disk Access of ViyGuestTools.app counts for commands and copies too.
    public static let sharedAccess = Capability(rawValue: "exec.access.v1")
}

public struct Hello: Codable, Equatable, Sendable {
    public var proto: Int
    public var role: PeerRole
    public var version: String
    public var os: String?
    public var build: String?
    public var user: String?
    public var clientId: String?
    /// How the session scrolls; set at login.
    public var naturalScrolling: Bool?
    public var capabilities: [Capability]
    /// Where the runner can dial this part, while it waits for that. See `DialedLink`.
    public var port: UInt32?

    public init(role: PeerRole, version: String, os: String? = nil, build: String? = nil, user: String? = nil,
                clientId: String? = nil, naturalScrolling: Bool? = nil, capabilities: [Capability] = [], proto: Int = protocolVersion) {
        self.proto = proto; self.role = role; self.version = version; self.os = os; self.build = build
        self.user = user; self.clientId = clientId; self.naturalScrolling = naturalScrolling; self.capabilities = capabilities
    }
}

public struct Welcome: Codable, Equatable, Sendable {
    public var proto: Int
    public var capabilities: [Capability]
    public init(capabilities: [Capability] = [], proto: Int = protocolVersion) {
        self.proto = proto; self.capabilities = capabilities
    }
}

public struct Request: Codable, Equatable, Sendable {
    public var id: UInt64
    public var method: String
    public var params: JSONValue
    public init(id: UInt64, method: String, params: JSONValue = .object([:])) {
        self.id = id; self.method = method; self.params = params
    }
}

public struct Response: Codable, Equatable, Sendable {
    public var id: UInt64
    public var result: JSONValue?
    public var error: ViyError?
    public init(id: UInt64, result: JSONValue) { self.id = id; self.result = result }
    public init(id: UInt64, error: ViyError) { self.id = id; self.error = error }
}

/// Every error a client can see.
public struct ViyError: Error, Codable, Equatable, Sendable {
    public struct Code: RawRepresentable, Codable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
    }
    public var code: Code
    public var message: String
    public var hint: String?
    public init(_ code: Code, _ message: String, hint: String? = nil) {
        self.code = code; self.message = message; self.hint = hint
    }
}

extension ViyError.Code {
    public static let vmNotFound = Self(rawValue: "vm_not_found")
    public static let vmExists = Self(rawValue: "vm_exists")
    public static let vmInUse = Self(rawValue: "vm_in_use")
    public static let vmLimit = Self(rawValue: "vm_limit")
    public static let vmNotRunning = Self(rawValue: "vm_not_running")
    public static let vmPaused = Self(rawValue: "vm_paused")
    public static let vmFailed = Self(rawValue: "vm_failed")
    public static let badVM = Self(rawValue: "bad_vm")
    public static let identityInUse = Self(rawValue: "identity_in_use")
    public static let cloneUnsupported = Self(rawValue: "clone_unsupported")
    public static let accessibilityNotGranted = Self(rawValue: "accessibility_not_granted")
    public static let credentialNotFound = Self(rawValue: "credential_not_found")
    public static let keychainUnavailable = Self(rawValue: "keychain_unavailable")
    /// The person at the Mac did not confirm.
    public static let userRefused = Self(rawValue: "user_refused")
    public static let notSecureField = Self(rawValue: "not_secure_field")
    /// The account may not be typed into this application or page.
    public static let wrongPlace = Self(rawValue: "wrong_place")
    public static let noEditableField = Self(rawValue: "no_editable_field")
    public static let staleRef = Self(rawValue: "stale_ref")
    public static let actionUnsupported = Self(rawValue: "action_unsupported")
    public static let elementNotFound = Self(rawValue: "element_not_found")
    /// Several fit, and none of them was taken.
    public static let elementAmbiguous = Self(rawValue: "element_ambiguous")
    public static let commandNotFound = Self(rawValue: "command_not_found")
    /// It ended without the text that was waited for.
    public static let commandEnded = Self(rawValue: "command_ended")
    public static let windowNotFound = Self(rawValue: "window_not_found")
    public static let guestNotConnected = Self(rawValue: "guest_not_connected")
    public static let unmappedCharacter = Self(rawValue: "unmapped_character")
    public static let personInControl = Self(rawValue: "person_in_control")
    public static let captureFailed = Self(rawValue: "capture_failed")
    public static let timeout = Self(rawValue: "timeout")
    public static let toolsOutdated = Self(rawValue: "tools_outdated")
    /// A registry of images refused, or could not be reached.
    public static let registryFailed = Self(rawValue: "registry_failed")
    public static let badRequest = Self(rawValue: "bad_request")
    public static let internalError = Self(rawValue: "internal")
}

extension ViyError: LocalizedError, CustomStringConvertible {
    public var errorDescription: String? { description }
    public var description: String { "\(code.rawValue): \(message)" + (hint.map { " (\($0))" } ?? "") }
}

public enum Message: Equatable, Sendable {
    case hello(Hello), welcome(Welcome), request(Request), response(Response), event(GuestEvent)
    /// Ping and pong keep the link checked and carry nothing.
    case ping, pong
}

extension Message: Codable {
    private enum Keys: String, CodingKey { case kind }
    private enum Kind: String, Codable { case hello, welcome, request, response, event, ping, pong }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .hello: self = .hello(try Hello(from: decoder))
        case .welcome: self = .welcome(try Welcome(from: decoder))
        case .request: self = .request(try Request(from: decoder))
        case .response: self = .response(try Response(from: decoder))
        case .event: self = .event(try GuestEvent(from: decoder))
        case .ping: self = .ping
        case .pong: self = .pong
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .hello(let v): try c.encode(Kind.hello, forKey: .kind); try v.encode(to: encoder)
        case .welcome(let v): try c.encode(Kind.welcome, forKey: .kind); try v.encode(to: encoder)
        case .request(let v): try c.encode(Kind.request, forKey: .kind); try v.encode(to: encoder)
        case .response(let v): try c.encode(Kind.response, forKey: .kind); try v.encode(to: encoder)
        case .event(let v): try c.encode(Kind.event, forKey: .kind); try v.encode(to: encoder)
        case .ping: try c.encode(Kind.ping, forKey: .kind)
        case .pong: try c.encode(Kind.pong, forKey: .kind)
        }
    }

    public func frame() throws -> Frame { .json(try JSONEncoder().encode(self)) }
    public init(json: Data) throws { self = try JSONDecoder().decode(Message.self, from: json) }
}

/// Answers a `hello`, or says why the peer can't be served.
public func handshake(_ hello: Hello) throws -> Welcome {
    guard hello.proto == protocolVersion else {
        let hint = hello.role == .client ? "Use the same version of viy for both." : "Run: viy tools update <vm>"
        throw ViyError(.toolsOutdated, "Protocol \(hello.proto) from \(hello.role.rawValue), expected \(protocolVersion).", hint: hint)
    }
    return Welcome()
}

/// Port of the runner on the host, for vsock connections from the guest.
public let guestPort: UInt32 = 51900

/// `clock.set`: seconds since 1970, and in the answer how late the guest's clock was.
public struct ClockRequest: Codable, Sendable { public var time: Double; public init(time: Double) { self.time = time } }
public struct ClockAnswer: Codable, Sendable { public var late: Double; public init(late: Double) { self.late = late } }

/// `pointer.get`: where the mouse is, in points from the top left of the screen.
public struct PointerPlace: Codable, Equatable, Sendable { public var x, y: Double; public init(x: Double, y: Double) { self.x = x; self.y = y } }

/// `screen.draw`: the guest changed the screen by something that nobody sees, so a new picture of it has to come. `unseen` says why none
/// can: the display there is off, for example.
public struct ScreenDrawn: Codable, Equatable, Sendable { public var unseen: String?; public init(unseen: String? = nil) { self.unseen = unseen } }
extension Capability { public static let drawing = Capability(rawValue: "screen.draw.v1") }

/// `disk.grow`: the main partition and its APFS container in bytes, after the container took the space.
public struct DiskGrowAnswer: Codable, Sendable { public var partition, container: Int64; public init(partition: Int64, container: Int64) { self.partition = partition; self.container = container } }
extension Capability { public static let growDisk = Capability(rawValue: "disk.grow.v1") }

/// The runner pings this often; a side that hears nothing for `linkTimeout` takes the link as lost.
public let pingInterval = 5.0
public let linkTimeout = 15.0
