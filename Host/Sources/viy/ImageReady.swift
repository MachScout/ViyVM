import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

struct Ready: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Make an image whose copies go on from a ready desktop in seconds, instead of booting.",
        discussion: """
        It boots a copy of the image, waits until macOS there is at rest, saves it, and makes an image of that. It takes one to three minutes and one \
        of the two places for running VMs. Then:

          viy image ready sequoia
          viy clone sequoia-ready work
          viy start work --wait

        Only one copy can run at a time: macOS goes on from a saved state only with the ECID and the network address it was saved with, so all \
        copies have the same. For VMs side by side copy the image itself, or let a copy boot: viy start <vm> --fresh. The state takes as \
        much room as the memory in use, and works only on this Mac, with this version of macOS and of ViyVM. After a change the same command \
        makes it anew; while nothing has changed it does nothing.
        """)
    @Argument(help: "Image to start from.") var image: String
    @Argument(help: "Name of the new image; <image>-ready without it.") var name: String?
    @Flag(help: "Take the network of the copies under control, for: viy net. It can't be added later.") var net = false
    @OptionGroup var common: Common

    /// What is already there under the name of the new image.
    enum Found: Equatable { case nothing, fits, old }
    static func look(_ home: Home, _ name: String, _ mark: ReadyMark) throws -> Found {
        guard home.names(.images).contains(name) else { return .nothing }
        let there = try home.open(.images, name)
        guard let m = there.meta.ready, m.tests != true, m.image == mark.image else {
            throw ViyError(.vmExists, "\"\(name)\" already exists, and it is no ready image of \(mark.image).", hint: "Give the new one another name: viy image ready \(mark.image) <name>")
        }
        return m.key == mark.key && there.savedAt != nil ? .fits : .old
    }

    func run() throws {
        guard let me = Bundle.main.executableURL else { throw ViyError(.internalError, "Can't find the viy program.") }
        let home = common.home, source = try home.open(.images, image), name = name ?? "\(image)-ready"
        try Home.check(name: name)
        guard source.meta.ready == nil else { throw ViyError(.badRequest, "\(image) is a ready image itself.", hint: "Make it from the image it came from: viy image ready \(source.meta.ready!.image)") }
        let mark = ReadyMark(image: image, use: ReadyMark.use(network: net), key: try ReadyMark.key(of: source, network: net))
        let found = try Self.look(home, name, mark)
        if found == .fits { return common.done("\(name) is up to date") }
        try home.checkRoomForState(of: source)

        // Of one that was interrupted: its owner is gone, and it has switched itself off.
        let vm = "\(name.prefix(57))-making"
        if home.names(.vms).contains(vm) {
            guard let owner = try home.open(.vms, vm).meta.testOwner, !owner.isAlive else { throw ViyError(.vmExists, "The VM \(vm) is there already: \(name) is being made, or the VM is yours.", hint: "See: viy list") }
            if VMLock.isHeld(try home.bundleURL(.vms, vm)) { try? home.stop(vm, force: true) }
            try home.deleteVM(vm)
        }
        var copy = try home.clone(image, from: .images, to: vm, state: false, testOwner: .current)
        // The user is looked for by the name of the image, and the new one has another.
        if copy.meta.macAccount == nil { copy.meta.macAccount = "macos:\(image)"; try copy.save() }
        defer {
            if let folder = try? home.bundleURL(.vms, vm), VMLock.isHeld(folder) { try? home.stop(vm, force: true) }
            try? home.deleteVM(vm)
        }
        tell(found == .old ? "\(name) is out of date. Starting a copy of \(image)" : "Starting a copy of \(image)")
        try home.start(vm, executable: me.resolvingSymlinksInPath(), network: net, waitForGuest: true)
        tell("Waiting until macOS there is at rest")
        if !(try home.waitUntilCalm(vm)) { tell("It did not come to rest, saving it as it is") }
        tell("Saving it")
        try home.makeReady(vm, name: name, mark: mark)
        common.done("Created the image \(name). Copies of it go on at once, one at a time: viy clone \(name) <vm>. For VMs side by side: viy clone \(image) <vm>")
    }

    private func tell(_ text: String) { if !common.json { FileHandle.standardError.write(Data((text + "\n").utf8)) } }
}
