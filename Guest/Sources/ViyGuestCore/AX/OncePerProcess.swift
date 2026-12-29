import Foundation

/// Does something once for every process, and again if it did not work.
public final class OncePerProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var done: Set<Int32> = []
    public init() {}

    /// Nil when it was done before, otherwise whether it worked now.
    public func run(_ pid: Int32, _ job: () -> Bool) -> Bool? {
        lock.lock(); defer { lock.unlock() }
        if done.contains(pid) { return nil }
        let worked = job()
        if worked { done.insert(pid) }
        return worked
    }

    /// Process numbers are used again.
    public func forget(_ pid: Int32) { lock.lock(); done.remove(pid); lock.unlock() }
}
