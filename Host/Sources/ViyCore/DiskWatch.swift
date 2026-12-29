import Foundation

/// Tells when the disk with a folder goes away. Also when it is back a second later all files on it are closed for good, the lock of a VM
/// among them: seen with an external SSD that lost its connection for four seconds (macOS 27.4).
public final class DiskWatch: Sendable {
    private let source: any DispatchSourceFileSystemObject

    public init?(_ folder: URL, _ gone: @escaping @Sendable () -> Void) {
        // Opened only for events, it does not keep anybody from ejecting the disk.
        let fd = open(folder.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .revoke, queue: .global(qos: .userInitiated))
        source.setEventHandler(handler: gone)
        source.setCancelHandler { close(fd) }
        source.activate()
    }

    deinit { source.cancel() }
}
