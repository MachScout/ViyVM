import Foundation

/// The IPv4 address of a VM, and who says so.
public struct VMAddress: Codable, Equatable, Sendable {
    public struct Source: RawRepresentable, Codable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        /// macOS in the VM has this address now.
        public static let guestTools = Source(rawValue: "guest_tools")
        /// This Mac gave it to the VM since its start. What macOS there made of it nobody has asked.
        public static let leases = Source(rawValue: "leases")
    }
    public var ip: String
    public var source: Source
    public init(ip: String, source: Source) { self.ip = ip; self.source = source }
}

/// `vm.ip`: waits so many seconds for an address, or not at all.
public struct AddressRequest: Codable, Sendable {
    public static let longest = 600.0
    public var wait: Double?
    public init(wait: Double? = nil) { self.wait = wait }
    /// On both sides: a client makes a time limit from the number before the runner sees it.
    public func check() throws {
        guard (0...Self.longest).contains(wait ?? 0) else { throw ViyError(.badRequest, "An address can be waited for up to \(Int(Self.longest)) seconds.") }
    }
}

extension ViyError.Code {
    /// Nobody can tell the address for certain now.
    public static let addressUnknown = Self(rawValue: "address_unknown")
}
