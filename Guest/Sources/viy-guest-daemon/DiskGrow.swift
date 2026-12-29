import Foundation
import ViyGuestCore
import ViyProtocol

/// Lets the system volume take the space that the host added to its partition.
enum DiskGrow {
    static func run() throws -> DiskGrowAnswer {
        func ask(_ what: String) throws -> [String: Any] {
            let r = try UserProcess.asRoot(["/usr/sbin/diskutil", "info", "-plist", what], timeout: 30)
            guard r.status == 0, let p = try PropertyListSerialization.propertyList(from: Data(r.output.utf8), format: nil) as? [String: Any] else { throw ViyError(.internalError, "diskutil info \(what) failed: \(r.errors)") }
            return p
        }
        func state() throws -> (store: String, answer: DiskGrowAnswer) {
            let root = try ask("/")
            guard let store = (root["APFSPhysicalStores"] as? [[String: Any]])?.first?["APFSPhysicalStore"] as? String, let container = root["APFSContainerSize"] as? Int64,
                  let partition = try ask(store)["Size"] as? Int64 else { throw ViyError(.internalError, "The disk of the system was not recognized.") }
            return (store, DiskGrowAnswer(partition: partition, container: container))
        }
        let now = try state()
        // "All the space" (0) failed with -69519 on some disks, and an exact size a little below the partition did not.
        let size = now.answer.partition / 1_000_000_000
        if now.answer.container >= size * 1_000_000_000 { return now.answer }
        let r = try UserProcess.asRoot(["/usr/sbin/diskutil", "apfs", "resizeContainer", now.store, "\(size)g"], timeout: 150)
        guard r.status == 0 else { throw ViyError(.internalError, "resizeContainer failed: \((r.errors + r.output).suffix(400))") }
        return try state().answer
    }
}
