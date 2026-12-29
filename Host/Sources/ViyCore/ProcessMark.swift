import Foundation

/// A process, told apart from a later one with the same number.
public struct ProcessMark: Codable, Equatable, Sendable {
    public var pid: Int32
    /// When it started, in microseconds.
    public var started: UInt64

    public init?(pid: Int32) {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) == Int32(MemoryLayout<proc_bsdinfo>.size), info.pbi_status != UInt32(SZOMB) else { return nil }
        self.pid = pid; started = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }
    public static var current: ProcessMark { ProcessMark(pid: getpid())! }
    public var isAlive: Bool { ProcessMark(pid: pid) == self }
}
