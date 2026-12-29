import Foundation

/// What was written stays, also when the VM is switched off hard in the next moment.
///
/// `fsync` is not enough for that: on APFS of macOS 27 a file made just before, with `fsync`, was gone after `viy stop --force`. The full one ends
/// the transaction of the file system, and with it goes all that was made or renamed until then.
public enum Disk {
    public static func settle(_ fd: Int32) { if fcntl(fd, F_FULLFSYNC) != 0 { fsync(fd) } }
    public static func settle(_ path: String) {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        settle(fd); close(fd)
    }
}
