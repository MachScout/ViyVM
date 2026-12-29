import Foundation
import ViyProtocol

/// What is kept about each time the picture of a VM stood still, for whoever looks for the cause: a folder named by the time, in that of
/// the VM. Nobody knows how to bring such a picture about, and mostly it is a test that meets one and then deletes its VM, so these
/// folders outlive the VM.
public enum FrozenPictures {
    /// How many of a VM are kept, and how many of all VMs that are gone. One takes a few MB.
    public static let kept = 5
    static let keptAfter = 30

    /// A new folder for a VM. The oldest one makes room for it.
    public static func folder(for vm: VMBundle, now: Date = Date()) throws -> URL {
        guard isOwn(vm.frozen, orNew: true) else { throw ViyError(.internalError, "\(vm.frozen.path) is not a folder of ViyVM.") }
        thin(vm.frozen, to: kept - 1)
        let new = vm.frozen.appending(path: Journal.stamp(now.timeIntervalSince1970))
        do { try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true) } catch { throw ViyError(.internalError, "Can't make \(new.path): \(error.localizedDescription)") }
        return new
    }

    /// Before the VM is deleted.
    static func outlive(_ vm: VMBundle, in home: Home) {
        guard isOwn(vm.frozen) else { return }
        let files = FileManager.default, all = sets(vm.frozen), folder = home.frozenFolder
        guard !all.isEmpty else { return }
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        for s in all { try? files.moveItem(at: vm.frozen.appending(path: s), to: folder.appending(path: "\(s)-\(vm.name)")) }
        thin(folder, to: keptAfter)
    }

    /// A VM may come from somebody else, with a link here that leads to files of the person.
    private static func isOwn(_ folder: URL, orNew: Bool = false) -> Bool {
        var s = stat()
        return lstat(folder.path, &s) == 0 ? s.st_mode & S_IFMT == S_IFDIR : orNew && errno == ENOENT
    }
    /// By name, and so by time. Only names that `Journal.stamp` makes, with that of the VM behind them once it is gone.
    private static func sets(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.prefixMatch(of: /\d{4}-\d\d-\d\dT\d{6}Z/) != nil }.sorted()
    }
    private static func thin(_ folder: URL, to count: Int) { for old in sets(folder).dropLast(count) { try? FileManager.default.removeItem(at: folder.appending(path: old)) } }

    /// Said wherever somebody may take what such a picture shows for the present.
    public static func told(_ seconds: Double) -> String { "the picture of the screen is \(Int(seconds)) s old: macOS there goes on, but no new one comes" }
    public static func warning(_ seconds: Double) -> String { told(seconds) + ". Go by the windows and elements; if it stays so, stop the VM and start it again" }
}

extension VMBundle { public var frozen: URL { url.appending(path: "frozen") } }
extension Home { public var frozenFolder: URL { url.appending(path: "frozen") } }

/// Where the threads of the guest tools in the user's session wait, and those of the services of macOS that they ask: also in the
/// kernel, and how long ago each ran last. To be run as root.
public enum GuestStacks {
    public static let script = """
        date; uptime; ps -Axo pcpu,stat,etime,comm -r | head -12
        d=$(mktemp -d); /usr/sbin/spindump -notarget 1 -o $d/all.txt 2>&1 | grep -i error
        awk '/^Process: /{on = $2 ~ /^(ViyGuestTools|WindowServer|launchservicesd|tccd)$/} on' $d/all.txt | head -c 900000; rm -rf $d
        """
}
