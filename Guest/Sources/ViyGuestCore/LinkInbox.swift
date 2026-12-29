import Foundation

/// Where a connection arrives that the runner has made. It takes one only while somebody waits for it: another one has no use and is closed,
/// so the runner sees at once that nobody wants it.
public final class LinkInbox: @unchecked Sendable {
    private let lock = NSCondition()
    private var isOpen = false
    private var came: Int32?
    private let onOpen: @Sendable () -> UInt32?, onShut: @Sendable () -> Void

    /// `onOpen` opens the door for it and tells the port; `onShut` closes that.
    public init(onOpen: @escaping @Sendable () -> UInt32?, onShut: @escaping @Sendable () -> Void = {}) { self.onOpen = onOpen; self.onShut = onShut }

    /// Before the runner is told. Nil when there is no port to dial.
    func open() -> UInt32? { lock.lock(); isOpen = true; lock.unlock(); return onOpen() }

    /// Takes over the descriptor.
    @discardableResult
    public func put(_ fd: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard isOpen else { Darwin.close(fd); return false }
        if let old = came { Darwin.close(old) }
        came = fd; lock.signal()
        return true
    }

    func take(seconds: Double) -> Int32? {
        let end = Date().addingTimeInterval(seconds)
        lock.lock(); defer { lock.unlock() }
        while came == nil, lock.wait(until: end) {}
        defer { came = nil }
        return came
    }

    func shut() {
        lock.lock()
        let was = isOpen
        isOpen = false
        if let came { Darwin.close(came) }
        came = nil
        lock.unlock()
        if was { onShut() }
    }
}
