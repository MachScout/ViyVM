import Foundation
import ViyProtocol

/// What to say about the password of a VM's user before anybody needs it.
public enum AccountNote {
    /// One line when no password is saved for the user of the VM; nil when there is one, or when that can't be known now.
    public static func text(_ vm: String, _ home: Home) -> String? { text(vm, home, Credentials.store()) }

    /// The same for an image that was pulled: the password stayed on the Mac where the image was built.
    public static func text(image name: String, _ home: Home) -> String? { text(image: name, home, Credentials.store()) }

    static func text(image name: String, _ home: Home, _ store: any CredentialStore) -> String? {
        guard let meta = try? home.open(.images, name).meta, let known = try? store.names() else { return nil }
        let account = meta.macAccount ?? "macos:\(name)"
        guard known[account] == nil, known["macos"] == nil else { return nil }
        return "The password of the user of this image is not saved on this Mac. macOS in its VMs asks for it in System Settings. Save it once: viy credentials set \(ShellWord.told(account)) --field login --field password"
    }

    static func text(_ vm: String, _ home: Home, _ store: any CredentialStore) -> String? {
        guard let meta = try? home.open(.vms, vm).meta, let known = try? store.names() else { return nil }
        var command = MacAccount.command(vm: vm, meta)
        // The first that exists is the one that would be typed. Entries that don't name their fields prove nothing.
        if let name = MacAccount.names(vm: vm, meta).first(where: { known[$0] != nil }), let fields = known[name] {
            guard !fields.isEmpty, !fields.contains("password") else { return nil }
            command = "viy credentials set \(ShellWord.told(name)) --field password"
        }
        // Asked from another Mac, where the command would save it in the wrong place.
        let there = ProcessInfo.processInfo.environment["VIY_FAR"] == nil ? "" : " on the Mac of the VM"
        return "The password of the user of this VM is not saved. macOS will ask for it in System Settings, so a person should save it now\(there), once for all VMs of this image: \(command)"
    }
}
