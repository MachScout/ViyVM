import Foundation
import ViyCore
import ViyProtocol

extension Home {
    /// Installs the guest tools in an image that came without them. It works in a copy that takes the place of the image at the end, so an image that
    /// this fails for stays as it was. `accountName` is where the user is in the credentials.
    @discardableResult
    public func installTools(inImage name: String, account: GuestAccount, accountName: String?, accessibility: Bool = false, program: URL = Programs.viy, tell: @escaping (String) -> Void = { _ in }) throws -> VMBundle {
        let image = try open(.images, name), vm = Self.importVM(name), itself = image.url.fileID
        try clearAway(vm)
        guard placesTaken(except: "") < 2 else { throw Installer.noPlace }
        var b = try clone(name, from: .images, to: vm, identity: .keep, state: false, testOwner: .current)
        defer { try? clearAway(vm, whoever: true) }
        // As at a build: the steps know places on the usual screen only.
        b.config.display = (1280, 800); b.meta.extras?.retina = nil
        try b.save()
        let d = Quiet(home: self, name: vm, program: program, say: tell)
        d.isOurs = false
        let has = try d.installTools(disk: Programs.guestToolsDisk, account: account)
        if accessibility, has != true { try d.grantAccessibility(account) }

        let next = folder(.images).appending(path: ".partial-\(UUID().uuidString)")
        var made = try Self.copy(open(.vms, vm), to: next)
        defer { try? FileManager.default.removeItem(at: next) }
        made.config.display = image.config.display
        made.meta.extras = image.meta.extras; made.meta.origin = image.meta.origin; made.meta.accessibility = accessibility ? true : has; made.meta.macAccount = accountName
        try made.save()
        // The rules of the image, not those that its copy got as a new VM.
        try Self.changePolicy(in: next) { $0 = try Self.policy(in: image.url) }
        try replace(image, itself, with: next)
        return try VMBundle(url: image.url)
    }

    /// `itself` is what the image was before the work: only that is replaced.
    func replace(_ image: VMBundle, _ itself: FileID?, with next: URL) throws {
        // It took minutes, and the image was free: another one may have its name by now.
        func gone() -> ViyError { ViyError(.vmExists, "The image \"\(image.name)\" was deleted or replaced meanwhile, so the guest tools were not put into it.", hint: "See: viy image list") }
        guard image.url.fileID == itself else { throw gone() }
        let lock = try VMLock(image.url, .exclusive); defer { lock.release() }
        guard image.url.fileID == itself else { throw gone() }
        guard renamex_np(next.path, image.url.path, UInt32(RENAME_SWAP)) == 0 else { throw ViyError(.internalError, "Can't replace the image: \(String(cString: strerror(errno))).") }
    }

    static func importVM(_ name: String) -> String { "import-\(name.prefix(57))" }

    /// One that was interrupted leaves its VM behind, whose owner is gone then.
    private func clearAway(_ vm: String, whoever: Bool = false) throws {
        guard names(.vms).contains(vm) else { return }
        if !whoever {
            guard let owner = try open(.vms, vm).meta.testOwner, !owner.isAlive else { throw ViyError(.vmExists, "The VM \(vm) is there already: guest tools are being installed, or the VM is yours.", hint: "See: viy list") }
        }
        if VMLock.isHeld(try bundleURL(.vms, vm)) { try stop(vm, force: true) }
        try deleteVM(vm)
    }

    /// How a person puts the guest tools into an image that has none.
    public static func toolsByHand(_ image: String) -> [String] {
        let vm = "\(image.prefix(50))-tools"
        return ["viy clone \(image) \(vm)", "viy start \(vm) --window --disk \(ShellWord.told(Programs.guestToolsDisk.path))",
                #"In Terminal of the VM: sudo "/Volumes/ViyVM Guest Tools/install.sh""#,
                "viy stop \(vm)", "viy image make \(vm) \(image.prefix(50))-with-tools"]
    }
}
