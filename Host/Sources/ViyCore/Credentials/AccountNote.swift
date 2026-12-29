import CryptoKit
import Foundation
import ViyProtocol

/// What to say about the password of a VM's user before anybody needs it.
public enum AccountNote {
    /// The text for a VM, once for all VMs of its image: whoever has decided to do without the password has no use for it before every start.
    /// What really needs the password says so itself, at that moment.
    public static func once(_ vm: String, _ home: Home) -> String? { once(vm, home, Credentials.store()) }

    static func once(_ vm: String, _ home: Home, _ store: any CredentialStore) -> String? {
        guard let meta = try? home.open(.vms, vm).meta, let known = try? store.names() else { return nil }
        let told = home.url.appending(path: "run/told"), key = SHA256.hash(data: Data((meta.macAccount ?? meta.origin ?? vm).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let mark = told.appending(path: key).path
        guard let text = text(vm, meta, known) else {
            // When the account is removed one day, that is news again.
            // The password of this one VM says nothing about the others of its image.
            if [meta.macAccount ?? "macos:\(meta.origin ?? vm)", "macos"].contains(where: { known[$0].map { $0.isEmpty || $0.contains("password") } == true }) { unlink(mark) }
            return nil
        }
        try? FileManager.default.createDirectory(at: told, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Only the one who makes the file tells it, also of several programs at once.
        let fd = Darwin.open(mark, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        if fd < 0, errno == EEXIST { return nil }
        if fd >= 0 { close(fd) }
        return text
    }

    /// The same for an image that was pulled: the password stayed on the Mac where the image was built.
    public static func text(image name: String, _ home: Home) -> String? { text(image: name, home, Credentials.store()) }

    static func text(image name: String, _ home: Home, _ store: any CredentialStore) -> String? {
        guard let meta = try? home.open(.images, name).meta, let known = try? store.names() else { return nil }
        let account = meta.macAccount ?? "macos:\(name)"
        guard known[account] == nil, known["macos"] == nil else { return nil }
        return "The password of the user of this image is not saved on this Mac. macOS in its VMs asks for it in System Settings. Save it once: viy credentials set \(ShellWord.told(account)) --field login --field password"
    }

    /// One line when no password is saved for the user of the VM; nil when there is one, or when that can't be known now.
    static func text(_ vm: String, _ home: Home, _ store: any CredentialStore) -> String? {
        guard let meta = try? home.open(.vms, vm).meta, let known = try? store.names() else { return nil }
        return text(vm, meta, known)
    }

    private static func text(_ vm: String, _ meta: VMMeta, _ known: [String: Set<String>]) -> String? {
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
