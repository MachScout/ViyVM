import Foundation
import ViyCore
import ViyProtocol

/// Who the new machine is: the hardware model and the ECID, set before macOS is installed.
public struct NewIdentity: Codable, Sendable, Equatable {
    public var model, identifier: Data
    public init(model: Data, identifier: Data) { self.model = model; self.identifier = identifier }

    /// The old way: the UDID is `0000FE00-<ECID>`, known before the machine exists.
    public init(ecid: UInt64) { self.init(model: MachineIdentity.v1Model(), identifier: MachineIdentity.identifier(ecid: ecid)) }

    public var udid: String? { MachineIdentity.udid(model: model, identifier: identifier) }

    /// Takes it from a VM of ViyVM or Tart (`config.json`), or of VirtualBuddy (`HardwareModel`, `MachineIdentifier`). The VM is only read.
    public init(from folder: URL) throws {
        let files = FileManager.default
        func bad(_ why: String) -> ViyError {
            ViyError(.badRequest, "No identity in \(folder.path): \(why).", hint: "Give the folder of a VM of ViyVM, Tart or VirtualBuddy. For other tools use --ecid.")
        }
        if files.fileExists(atPath: folder.appending(path: "config.json").path) {
            let b = try VMBundle(url: folder)
            self.init(model: b.config.hardwareModel, identifier: b.config.machineIdentifier)
        } else if let m = try? Data(contentsOf: folder.appending(path: "HardwareModel")), let i = try? Data(contentsOf: folder.appending(path: "MachineIdentifier")) {
            self.init(model: m, identifier: i)
        } else { throw bad("there is no config.json, and no HardwareModel with MachineIdentifier") }
        guard MachineIdentity.modelVersion(model) != nil, MachineIdentity.ecid(identifier) != nil else { throw bad("it can't be read") }
    }
}
