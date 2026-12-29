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
            // Tart calls the file the same as ViyVM.
            guard !FileManager.default.fileExists(atPath: b.savedState.path) else {
                throw ViyError(.badVM, "\"\(b.name)\" is not shut down: its memory is saved, and its disk is as it was in the middle of the work.", hint: "Start it in the program it belongs to and shut it down, then try again.")
            }
            // Whoever made the folder also wrote its viy.json.
            b.meta = b.meta.fromElsewhere()
            return try Self.copy(b, to: target, fullCopy: fullCopy, state: false, shares: false, foreign: true)
        }
        // VirtualBuddy has other names for the same files, and keeps CPUs and memory in a file of its own.
        let who = try NewIdentity(from: folder), files = FileManager.default
        let disk = folder.appending(path: "Disk.img"), nvram = folder.appending(path: "AuxiliaryStorage")
        // Since macOS 26 VirtualBuddy can make disks in the format ASIF, and disks that hold only the changes to another one.
        if !files.fileExists(atPath: disk.path), let other = try files.contentsOfDirectory(atPath: folder.path).first(where: { $0.hasSuffix(".asif") }) {
            throw ViyError(.badVM, "The disk of this VM is \(other), and ViyVM takes only raw disks.",
                           hint: "If it is a whole disk, copy the VM in Finder, and in the copy run: diskutil image create from --format RAW \(ShellWord.told(other)) Disk.img. Then import the copy.")
        }
        for f in [disk, nvram] where !files.fileExists(atPath: f.path) { throw ViyError(.badVM, "\(folder.path) has no \(f.lastPathComponent).") }
        let said = BuddyHardware(folder), cpus = said?.cpus ?? 4, memory = said?.memory ?? 8 << 30, display = said?.display ?? ScreenSize(1280, 800)
        var b = VMBundle(url: folder, config: VMConfig(hardwareModel: who.model, machineIdentifier: who.identifier, macAddress: MachineIdentity.randomMAC(), cpuCount: cpus, cpuCountMin: min(cpus, 2),
                                                       memorySize: memory, memorySizeMin: min(memory, 4 << 30), width: display.width, height: display.height), meta: VMMeta())
        if said?.retina == true { var e = VMExtras(); e.retina = true; b.meta.extras = e }
        b.source = (disk, nvram)
        var made = try Self.copy(b, to: target, fullCopy: fullCopy, state: false, foreign: true)
        made.meta.origin = folder.deletingPathExtension().lastPathComponent
        try made.save()
        return made
    }
}

/// What `.vbdata/Config.plist` of a VM of VirtualBuddy says about its hardware. The names are those of `VBMacConfiguration` in its source. Each part is
/// read on its own: what another version writes in another way keeps the usual value.
struct BuddyHardware: Equatable {
    var cpus: Int?, memory: UInt64?
    /// In points, as in ViyVM.
    var display: ScreenSize?, retina = false

    init?(_ folder: URL) {
        guard let data = try? Data(contentsOf: folder.appending(path: ".vbdata/Config.plist")),
              let all = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], let hardware = all["hardware"] as? [String: Any] else { return nil }
        cpus = (hardware["cpuCount"] as? Int).flatMap { (1...256).contains($0) ? $0 : nil }
        memory = (hardware["memorySize"] as? UInt64).flatMap { (1 << 30...1 << 40).contains($0) ? $0 : nil }
        // Of several screens ViyVM has the first.
        guard let first = (hardware["displayDevices"] as? [[String: Any]])?.first, let width = first["width"] as? Int, let height = first["height"] as? Int else { return }
        // They are pixels there.
        let dense = first["pixelsPerInch"] as? Int ?? 0 >= Self.retinaFrom, half = ScreenSize(width / 2, height / 2), whole = ScreenSize(width, height)
        if dense, (try? half.check()) != nil { display = half; retina = true } else if (try? whole.check()) != nil { display = whole }
    }
    /// Seen with 1920×1080 pixels: macOS 27.3.1 makes a Retina screen at 144 but not at 125, macOS 13.6 at 150 but not at 144.
    static let retinaFrom = 144
}
