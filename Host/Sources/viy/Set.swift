import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

extension NetworkMode: ExpressibleByArgument {}

struct SetCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set", abstract: "Show or change the settings of a VM: CPUs, memory, disk, screen, network, sound, shared folders.",
        discussion: """
        Only a VM that is switched off can be changed. A saved state fits only the old settings, so with one a change also \
        needs --discard-state.

        A disk can only get bigger. macOS in the VM takes the new space at its next start; until then the old disk is kept.

        Shared folders appear in the VM in /Volumes/My Shared Files, for reading unless :rw is added. That also puts the folder \
        on the list of those that VMs may have: viy config shares.
        """)
    @Argument var vm: String
    @Option(help: "Number of CPUs.") var cpus: Int?
    @Option(help: "Memory in GB.") var memory: Int?
    @Option(help: "Make the disk this big, in GB.") var disk: Int?
    @Flag(help: "Take back a disk that has grown, if macOS there does not start with it.") var oldDisk = false
    @Option(help: "Size of the screen in points, like 1440x900.") var display: String?
    @Flag(inversion: .prefixedNo, help: "Two pixels for a point, as on the screens of Macs.") var retina: Bool?
    @Flag(inversion: .prefixedNo, help: "Play the sound of the VM on this Mac.") var sound: Bool?
    @Option(help: "usual, control (as with: viy start --net) or off.") var network: NetworkMode?
    @Flag(help: "Give it a new MAC address, so it gets another IP address.") var newMac = false
    @Option(help: "Share this folder of the Mac: <folder> or <folder>:rw. May be repeated.") var share: [String] = []
    @Option(help: "Stop sharing the folder with this name. May be repeated.") var unshare: [String] = []
    @Flag(help: "Give up the saved state.") var discardState = false
    @OptionGroup var common: Common

    struct Shown: Encodable {
        var name: String, cpus: Int, memoryGB: Double, diskGB, diskTakenGB: Double, diskPending: Bool, display: String, retina, sound: Bool, network: NetworkMode, mac: String, shares: [SharedFolder], saved: Bool
        init(_ b: VMBundle) {
            let s = VMSettings(b)
            func gb(_ n: Int64) -> Double { (Double(n) / 1e8).rounded() / 10 }
            name = b.name; cpus = s.cpus; memoryGB = (Double(s.memory) / Double(1 << 30) * 10).rounded() / 10; diskGB = gb(b.diskSize); diskTakenGB = gb(b.diskTaken); diskPending = b.meta.growth != nil
            display = "\(s.display)"; retina = s.retina; sound = s.sound; network = s.network; mac = s.mac; shares = s.shares; saved = b.savedAt != nil
        }
    }

    func validate() throws { if oldDisk, disk != nil { throw ValidationError("Use either --disk or --old-disk.") } }

    func run() throws {
        let home = common.home, screen = try display.map(ScreenSize.init(parsing:))
        let settings = cpus != nil || memory != nil || display != nil || retina != nil || sound != nil || network != nil || newMac || !share.isEmpty || !unshare.isEmpty
        if settings {
            let b = try home.configure(vm, discardState: discardState) { s in
                s.cpus = cpus ?? s.cpus; s.display = screen ?? s.display; s.retina = retina ?? s.retina; s.sound = sound ?? s.sound; s.network = network ?? s.network
                if let memory { s.memoryGB = memory }
                if newMac { s.mac = MachineIdentity.randomMAC() }
                for n in unshare {
                    guard let i = s.shares.firstIndex(where: { $0.name.lowercased() == n.lowercased() || $0.path == n }) else { throw ViyError(.badRequest, "No shared folder is called \"\(n)\".", hint: "See: viy set \(vm)") }
                    s.shares.remove(at: i)
                }
                for text in share {
                    let writable = text.hasSuffix(":rw"), url = URL(fileURLWithPath: writable ? String(text.dropLast(3)) : text)
                    if let i = s.shares.firstIndex(where: { $0.path == SharedFolder(url, besides: []).path }) { s.shares[i].writable = writable } else { s.shares.append(SharedFolder(url, writable: writable, besides: s.shares)) }
                }
            }
            if !common.json, Double(b.config.memorySize) > Double(ProcessInfo.processInfo.physicalMemory) * 0.75 { FileHandle.standardError.write(Data("viy: this is more than three quarters of the memory of this Mac, which may get slow.\n".utf8)) }
        }
        if oldDisk { try home.takeBackDisk(vm) }
        if let disk { try home.growDisk(vm, toGB: disk, discardState: discardState) }
        let s = Shown(try home.open(.vms, vm))
        if common.json { return Output.json(s) }
        print("CPUs     \(s.cpus)\nmemory   \(s.memoryGB.formatted(.number.locale(Locale(identifier: "en_US")))) GB\ndisk     \(s.diskGB) GB at most, \(s.diskTakenGB) GB taken on this Mac\(s.diskPending ? "; macOS there takes the new space at the next start" : "")")
        print("screen   \(s.display)\(s.retina ? ", Retina" : "")\nsound    \(s.sound ? "on" : "off")\nnetwork  \(s.network.rawValue), MAC \(s.mac)")
        let new = try home.strangeShares(try home.open(.vms, vm))
        for f in s.shares { print("shared   \(f.name): \(f.path)\(f.writable ? ", for writing too" : "")\(new.contains(f) ? "; not in the list of viy config shares" : "")") }
        if s.saved { print("It has a saved state, which only fits these settings.") }
    }
}
