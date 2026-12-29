import Foundation

/// What macOS starts on this Mac for one VM besides its runner. These processes have launchd as their parent and the same names for all
/// VMs, but launchd knows for whom it started each.
public struct VMProcesses: Equatable, Sendable {
    /// The VM itself.
    public var machine: Int32
    /// They draw for the programs in the VM, the window server among them. By number, which mostly means the oldest first.
    public var graphics: [Int32]

    /// Nil when launchd names none.
    public init?(runner: Int32) {
        guard let machine = Self.started(for: runner, "com.apple.Virtualization.VirtualMachine").first else { return nil }
        self.machine = machine; graphics = Self.started(for: machine, "com.apple.gpusw.ParavirtualizedGraphicsGPUTask")
    }

    private static func started(for pid: Int32, _ service: String) -> [Int32] { (try? MacReadings.output("/bin/launchctl", ["print", "pid/\(pid)"])).map { find(service, in: $0) } ?? [] }

    /// Each has a line with its pid, how it ended, and the name of the service with a number of its own. What does not run has 0 there.
    static func find(_ service: String, in said: String) -> [Int32] {
        said.split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.count == 3, words[2].hasPrefix(service + "."), let pid = Int32(words[0]), pid > 0 else { return nil }
            return pid
        }.sorted()
    }
}
