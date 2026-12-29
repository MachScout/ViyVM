import Foundation
@testable import ViyCore
import ViyProtocol

/// A temporary home, removed with the value's owner.
final class TestHome {
    let home: Home
    /// Never the one of the person at this Mac.
    var support: URL { home.url.appending(path: "support") }
    init() {
        home = Home(url: FileManager.default.temporaryDirectory.appending(path: "viy-test-\(UUID().uuidString.prefix(8))"))
        try! FileManager.default.createDirectory(at: home.url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: home.url) }

    @discardableResult
    func add(_ kind: Home.Kind, _ name: String, model: Data = MachineIdentity.v1Model(), ecid: UInt64 = 0x1122334455667788) throws -> VMBundle {
        let url = home.folder(kind).appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("disk".utf8).write(to: url.appending(path: "disk.img"))
        try Data("nvram".utf8).write(to: url.appending(path: "nvram.bin"))
        let config = VMConfig(hardwareModel: model, machineIdentifier: MachineIdentity.identifier(ecid: ecid), macAddress: "02:00:00:00:00:01",
                              cpuCount: 4, cpuCountMin: 2, memorySize: 8 << 30, memorySizeMin: 4 << 30)
        let b = VMBundle(url: url, config: config, meta: VMMeta())
        try b.save()
        return b
    }
}

/// Made-up new model: the code only looks at the version.
let v2Model = try! PropertyListSerialization.data(fromPropertyList: ["DataRepresentationVersion": 2], format: .binary, options: 0)

func code(_ body: () throws -> Void) -> ViyError.Code? {
    do { try body(); return nil } catch { return (error as? ViyError)?.code }
}
