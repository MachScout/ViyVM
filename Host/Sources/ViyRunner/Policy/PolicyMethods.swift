import ViyCore
import ViyProtocol

/// `vm.host_file`: the MCP server asks before it writes a picture on this Mac. The rules have been held against it when this is reached.
enum PolicyMethods: MethodFile {
    static let acts = [HostFileRequest.method: false]
    @MainActor static func answer(_ request: Request, _ host: VMHost, _ client: String) async throws -> Reply { Reply() }
}
