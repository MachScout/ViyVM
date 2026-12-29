import Foundation
import ViyProtocol

/// The size of a VM's screen in points.
public struct ScreenSize: Codable, Hashable, Sendable, CustomStringConvertible {
    public var width, height: Int
    public init(_ width: Int, _ height: Int) { self.width = width; self.height = height }
    public static let usual = [ScreenSize(1280, 800), .init(1440, 900), .init(1920, 1080), .init(2560, 1440)]

    /// `1440x900`, also with the sign ×.
    public init(parsing text: String) throws {
        let parts = text.lowercased().replacing("×", with: "x").split(separator: "x", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let w = parts[0], let h = parts[1] else { throw ViyError(.badRequest, "Bad size of the screen \"\(text)\".", hint: "Write it like 1440x900.") }
        self.init(w, h)
        try check()
    }
    public func check() throws {
        guard (800...7680).contains(width), (600...4320).contains(height) else { throw ViyError(.badRequest, "The screen can be from 800x600 to 7680x4320, not \(self).") }
    }
    public var description: String { "\(width)x\(height)" }
    public var words: String { "\(width) × \(height)" }
}

/// What a VM made from an IPSW gets when nothing else is said.
public struct NewVM: Codable, Equatable, Sendable {
    public var cpus = 4, memoryGB = 8, diskGB = 128
    public var display = ScreenSize(1280, 800)
    public init() {}

    public static let disks = 32...8192
    public static var cpuLimit: Int { ProcessInfo.processInfo.activeProcessorCount }
    public static var memoryLimitGB: Int { Int(ProcessInfo.processInfo.physicalMemory >> 30) }

    public func check() throws {
        guard (2...max(2, Self.cpuLimit)).contains(cpus) else { throw ViyError(.badRequest, "This Mac can give a VM 2 to \(Self.cpuLimit) CPUs, not \(cpus).") }
        guard (4...max(4, Self.memoryLimitGB)).contains(memoryGB) else { throw ViyError(.badRequest, "This Mac can give a VM 4 to \(Self.memoryLimitGB) GB of memory, not \(memoryGB).") }
        guard Self.disks.contains(diskGB) else { throw ViyError(.badRequest, "The disk has to be of \(Self.disks.lowerBound) to \(Self.disks.upperBound) GB, not \(diskGB).") }
        try display.check()
    }

    /// Settings made on another Mac may ask for more than this one has.
    public var fitted: NewVM {
        var n = self
        n.cpus = min(max(2, cpus), max(2, Self.cpuLimit)); n.memoryGB = min(max(4, memoryGB), max(4, Self.memoryLimitGB))
        return (try? n.check()) == nil ? NewVM() : n
    }
}
