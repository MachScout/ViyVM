extension ViyError.Code {
    /// A rule for agents says no.
    public static let notAllowed = Self(rawValue: "not_allowed")
    /// A rule for agents says that a person is asked, and nobody said yes.
    public static let notApproved = Self(rawValue: "not_approved")
}

/// To the runner: may the client write this file on this Mac? For files that the MCP server writes itself.
public struct HostFileRequest: Codable, Sendable {
    public static let method = "vm.host_file"
    /// Whole path of a new file.
    public var path: String
    public init(path: String) { self.path = path }
}
