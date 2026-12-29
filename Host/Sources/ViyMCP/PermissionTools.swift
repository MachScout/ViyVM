import MCP
import ViyProtocol

/// Tools for permissions that only a person can give.
enum PermissionTools: ToolFile {
    static let all: [Tool] = [
        Tool(name: "vm_permission", description: """
             Gives an application a permission through System Settings in one call, with the password of the VM's user, and tells the state at the end. \
             Do this instead of clicking through System Settings. It may take minutes; what is so already is left as it is. After a new build of the application call it again. \
             system_extension and network_filter: the application has to ask for them first, the extension before the filter.
             """,
             inputSchema: Schema.object([
                 "vm": Schema.string("Name of the VM"),
                 "permission": Schema.one(PermissionKind.allCases.map(\.rawValue), "network_filter answers the question whether the application may filter the network"),
                 "app": Schema.string("Bundle identifier of the application, also of one of macOS itself, such as com.apple.Terminal; full_disk_access also takes that of a system extension, and \(PermissionRequest.guestTools) for the commands of vm_exec and for vm_copy"),
                 "revoke": Schema.bool("True: take it away"),
             ], required: ["vm", "permission", "app"])),
    ]

    static func answer(_ name: String, _ a: ToolCalls.Arguments, _ call: (String, JSONValue, Double) throws -> JSONValue) throws -> [Tool.Content]? {
        guard name == "vm_permission" else { return nil }
        let word = try a.need("permission")
        guard let permission = PermissionKind(rawValue: word) else { throw ViyError(.badRequest, "There is no permission \"\(word)\".", hint: "Permissions: \(PermissionKind.allCases.map(\.rawValue).joined(separator: ", "))") }
        let r = PermissionRequest(permission: permission, app: try a.need("app"), revoke: a["revoke"]?.bool)
        let out: PermissionResult = try call("vm.permission", JSONValue(encoding: r), PermissionRequest.patience).decode()
        return [.text(out.lines.joined(separator: "\n"))]
    }
}
