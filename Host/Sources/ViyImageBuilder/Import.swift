import Foundation
import ViyCore
import ViyProtocol

extension Home {
    /// Copies a stopped VM of ViyVM, Tart or VirtualBuddy into the images. The original is only read.
    @discardableResult
    public func importImage(_ folder: URL, name: String, fullCopy: Bool = false) throws -> VMBundle {
        let target = try bundleURL(.images, name)
        if FileManager.default.fileExists(atPath: folder.appending(path: "config.json").path) {
            var b = try VMBundle(url: folder)
            // Whoever made the folder also wrote its viy.json.
            b.meta = b.meta.fromElsewhere()
            return try Self.copy(b, to: target, fullCopy: fullCopy, state: false, shares: false)
        }
        // VirtualBuddy has other names for the same files, and keeps CPUs and memory in a file of its own.
        let who = try NewIdentity(from: folder), files = FileManager.default
        let links = folder.appending(path: "Disk.img"), nvram = folder.appending(path: "AuxiliaryStorage")
        for f in [links, nvram] where !files.fileExists(atPath: f.path) { throw ViyError(.badVM, "\(folder.path) has no \(f.lastPathComponent).") }
        let view = files.temporaryDirectory.appending(path: "viy-import-\(UUID().uuidString)")
        try files.createDirectory(at: view, withIntermediateDirectories: true); defer { try? files.removeItem(at: view) }
        var b = VMBundle(url: view.appending(path: folder.deletingPathExtension().lastPathComponent),
                         config: VMConfig(hardwareModel: who.model, machineIdentifier: who.identifier, macAddress: MachineIdentity.randomMAC(), cpuCount: 4, cpuCountMin: 2, memorySize: 8 << 30, memorySizeMin: 4 << 30), meta: VMMeta())
        b.source = (links, nvram)
        try files.createDirectory(at: b.url, withIntermediateDirectories: true)
        return try Self.copy(b, to: target, fullCopy: fullCopy, state: false)
    }
}
