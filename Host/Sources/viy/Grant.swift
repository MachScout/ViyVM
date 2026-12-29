import ArgumentParser
import ViyCore
import ViyProtocol

/// `viy grant`: permissions that only a person can give.
struct Grant: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Give an application in the VM a permission, the way a person does in System Settings.",
        discussion: """
        Permissions: \(PermissionKind.allCases.map(\.rawValue).joined(separator: ", ")).
          viy grant vm full_disk_access com.example.MyApp      viy grant vm accessibility com.example.MyApp --revoke
          viy grant vm full_disk_access \(PermissionRequest.guestTools)
        The last one is for the commands of viy exec and for copies: then macOS does not ask whether the guest tools may read a folder.
        The application may be anywhere macOS knows it, also one of macOS itself, such as com.apple.Terminal; one outside of /Applications has to
        be opened once. It has to ask for system_extension and network_filter itself first.
        macOS asks for the password of the VM's user, so the account macos:<image> has to be saved: see viy credentials.
        It may take minutes on a slow disk. What is so already is left as it is.
        """)
    @Argument var vm: String
    @Argument(help: ArgumentHelp("One of those above.", valueName: "permission")) var permission: String
    @Argument(help: "Bundle identifier of the application, or of a system extension; or \(PermissionRequest.guestTools).") var bundleID: String
    @Flag(help: "Take it away instead.") var revoke = false
    @OptionGroup var common: Common

    func request() throws -> PermissionRequest {
        guard let p = PermissionKind(rawValue: permission.replacing("-", with: "_").lowercased()) else {
            throw ViyError(.badRequest, "There is no permission \"\(permission)\".", hint: "Permissions: \(PermissionKind.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return PermissionRequest(permission: p, app: bundleID, revoke: revoke ? true : nil)
    }

    func run() throws {
        let r: PermissionResult = try VMClient(home: common.home, vm: vm).call("vm.permission", request(), timeout: PermissionRequest.patience).result.decode()
        common.json ? Output.json(r) : print(r.lines.joined(separator: "\n"))
    }
}
