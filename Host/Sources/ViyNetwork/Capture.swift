import Foundation
import ViyProtocol

/// Packets as the VM sent and got them, in the file format of tcpdump and Wireshark.
final class Capture {
    private(set) var info: NetworkCapture
    private let file: UnsafeMutablePointer<FILE>, limit: Int

    init(_ url: URL, limit: Int) throws {
        // Never over a file that is there; only its owner may read what the VM said.
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0, let f = fdopen(fd, "w") else { throw ViyError(.badRequest, "Can't write \(url.path): \(String(cString: strerror(errno))).") }
        file = f; self.limit = limit; info = NetworkCapture(path: url.path)
        setvbuf(f, nil, _IOFBF, 1 << 18)
        put([0xa1b2_c3d4, 0x0004_0002, 0, 0, 65_535, 1])
    }
    private func put(_ words: [UInt32]) { info.bytes += words.count * 4; _ = words.withUnsafeBytes { fwrite($0.baseAddress, 1, $0.count, file) } }

    func write(_ f: UnsafeRawBufferPointer) {
        guard info.full != true else { return }
        guard info.bytes + f.count + 16 <= limit else { info.full = true; fflush(file); return }
        var t = timeval(); gettimeofday(&t, nil)
        put([UInt32(truncatingIfNeeded: t.tv_sec), UInt32(t.tv_usec), UInt32(f.count), UInt32(f.count)])
        // A full disk must not go unnoticed.
        if fwrite(f.baseAddress, 1, f.count, file) != f.count { info.full = true; return }
        info.packets += 1; info.bytes += f.count
    }
    func close() -> NetworkCapture { fclose(file); return info }
}
