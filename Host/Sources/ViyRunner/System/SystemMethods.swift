import ViyCore
import ViyProtocol

/// What an installer or anything else changed in the system. The guest tools do all of it; nothing on the screen changes, so it is also
/// allowed while a person has control.
enum SystemMethods: MethodFile {
    static let acts: [String: Bool] = ["vm.system_mark": false, "vm.system_marks": false, "vm.system_changes": false]

    @MainActor static func answer(_ request: Request, _ host: VMHost, _ client: String) async throws -> Reply {
        let (method, params, timeout) = try plan(request, host.guest.parts[.root]?.hello)
        return Reply(try await host.guest.call(.root, method, params, timeout: timeout))
    }

    /// The guest's method, its parameters, and how long its answer may take.
    static func plan(_ r: Request, _ hello: Hello?) throws -> (String, JSONValue, Double) {
        guard let hello else { throw GuestConnection.gone }
        guard hello.capabilities.contains(.systemChanges) else {
            throw ViyError(.toolsOutdated, "The guest tools of this VM (\(hello.version)) can't compare the system.", hint: "Update them: viy tools update <vm>")
        }
        switch r.method {
        case "vm.system_mark": return ("system.mark", try JSONValue(encoding: r.params.decode(SystemMarkRequest.self)), SystemMarkRequest.patience - 5)
        case "vm.system_marks": return ("system.marks", .object([:]), 30)
        default: return ("system.changes", try JSONValue(encoding: r.params.decode(SystemChangesRequest.self)), SystemMarkRequest.patience - 5)
        }
    }
}
