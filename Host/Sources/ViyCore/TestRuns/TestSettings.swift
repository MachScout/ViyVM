import Foundation
import ViyProtocol

/// What `viy test` is told: by its options, and by `viy-test.json` in the package for what is always the same.
public struct TestSettings: Codable, Equatable, Sendable {
    public static let fileName = "viy-test.json"

    /// Names of images.
    public var images: [String]?
    /// Versions of macOS, such as `15` or `15.6`: the newest image with Accessibility of each.
    public var macos: [String]?
    /// Names of `viy macs`, and `here` for this one. Without it only this Mac.
    public var macs: [String]?
    public var retry: Int?
    /// Folder of the report. In the file it begins at the package.
    public var out: String?
    public var filter: [String]?
    public var skip: [String]?
    /// For the tests. What is set outside counts more.
    public var environment: [String: String]?
    /// More words for `swift build` and `swift test`, such as `-c release`, or for pytest.
    public var options: [String]?

    public init() {}

    public static func read(_ package: URL) throws -> TestSettings {
        let url = package.appending(path: fileName)
        guard let data = try? Data(contentsOf: url) else { return TestSettings() }
        func bad(_ why: String) -> ViyError { ViyError(.badRequest, "\(fileName) can't be used: \(why).", hint: "It may have: \(keys.joined(separator: ", ")).") }
        let raw: JSONValue
        do { raw = try JSONDecoder().decode(JSONValue.self, from: data) } catch { throw bad("it is not valid JSON") }
        guard case .object(let o) = raw else { throw bad("it is not an object in { }") }
        // A mistyped key would be left out without a word.
        if let k = o.keys.sorted().first(where: { !keys.contains($0) }) { throw bad("\"\(k)\" is not known") }
        var s: TestSettings
        do { s = try JSONDecoder().decode(TestSettings.self, from: data) } catch let DecodingError.typeMismatch(_, c), let DecodingError.valueNotFound(_, c) {
            throw bad("\"\(c.codingPath.first?.stringValue ?? "")\" has a value of a wrong kind")
        }
        if let out = s.out { s.out = URL(filePath: (out as NSString).expandingTildeInPath, relativeTo: URL(filePath: package.path, directoryHint: .isDirectory)).standardizedFileURL.path }
        return s
    }
    static let keys = ["images", "macos", "macs", "retry", "out", "filter", "skip", "environment", "options"]

    /// `other` counts more. Images and versions of macOS are one choice: a command with one of them forgets both of the file.
    public func with(_ other: TestSettings) -> TestSettings {
        var s = self
        if other.images != nil || other.macos != nil { s.images = other.images; s.macos = other.macos }
        if let v = other.macs { s.macs = v }
        if let v = other.retry { s.retry = v }
        if let v = other.out { s.out = v }
        // An ID or a part of a name on the command line is meant to run just that.
        if let v = other.filter { s.filter = v }
        if let v = other.skip { s.skip = v }
        if let v = other.environment { s.environment = v }
        if let v = other.options { s.options = (s.options ?? []) + v }
        return s
    }
}

/// An image as tests see it, here or on another Mac.
public struct TestImage: Codable, Equatable, Sendable {
    public var name: String, os: String?, accessibility: Bool, created: Date?
    /// Set when tests made it for themselves.
    public var prepared: PreparedMark?
    /// macOS is not set up in it yet.
    public var needsSetup: Bool?
    /// Changes when its disk does.
    public var stamp: [String] = []
    public init(name: String, os: String?, accessibility: Bool, created: Date? = nil) { self.name = name; self.os = os; self.accessibility = accessibility; self.created = created }
    public init(_ b: VMBundle) throws {
        let disk = try FileManager.default.attributesOfItem(atPath: b.disk.path)
        self.init(name: b.name, os: b.meta.os, accessibility: b.meta.accessibility == true, created: b.meta.createdAt)
        prepared = b.meta.prepared; needsSetup = b.meta.needsSetup
        stamp = ["\((disk[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)", "\(disk[.size] ?? 0)", "\(disk[.systemFileNumber] ?? 0)"]
    }

    /// Not one that tests prepared for themselves, and not a half-finished one.
    var isForTests: Bool { prepared == nil && needsSetup != true }

    static func numbers(_ version: String) -> [Int]? {
        let n = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return (1...3).contains(n.count) && !n.contains(nil) ? n.map { $0! } : nil
    }
}

extension Home {
    public func testImages() -> [TestImage] { names(.images).compactMap { try? TestImage(open(.images, $0)) }.filter(\.isForTests) }
}

/// One of the systems that were asked for.
public enum TestWish: Equatable, Sendable, CustomStringConvertible {
    case image(String), macOS(String)

    public var description: String {
        switch self { case .image(let n): "image \"\(n)\""; case .macOS(let v): "image of macOS \(v) with Accessibility" }
    }
    /// For the report, when no Mac could take it.
    var title: String { switch self { case .image(let n): n; case .macOS(let v): "macOS \(v)" } }

    /// The image of a Mac for it. The newest: by the version of macOS, then by its age.
    func image(_ all: [TestImage]) -> TestImage? {
        switch self {
        case .image(let name): return all.first { $0.name == name }
        case .macOS(let version):
            guard let want = TestImage.numbers(version) else { return nil }
            let fit = all.compactMap { i in i.accessibility ? i.os.flatMap(TestImage.numbers).flatMap { $0.starts(with: want) ? (i, $0 + Array(repeating: 0, count: 3 - $0.count)) : nil } : nil }
            return fit.max { a, b in a.1 != b.1 ? a.1.lexicographicallyPrecedes(b.1) : (a.0.created ?? .distantPast, a.0.name) < (b.0.created ?? .distantPast, b.0.name) }?.0
        }
    }

    /// Each system once, and all that is wrong at once, before anything is built. What only a Mac may have that can't be used now stays in.
    public static func all(_ s: TestSettings, on places: [TestMac]) throws -> [TestWish] {
        var out: [TestWish] = []
        for w in (s.images ?? []).map(TestWish.image) + (s.macos ?? []).map(TestWish.macOS) where !out.contains(w) { out.append(w) }
        let there = places.flatMap { p in p.images.map { (p, $0) } }
        let known = "There are: " + (there.isEmpty ? "none" : there.map { p, i in "\(i.name)\(p.mac == nil ? "" : " \(p.name)") (macOS \(i.os ?? "unknown")\(i.accessibility ? "" : ", without Accessibility"))" }.joined(separator: ", ")) + "."
        guard !out.isEmpty else {
            throw ViyError(.badRequest, "Say on which systems to test. \(known)", hint: "Use --macos 13,15 or --images \(there.first?.1.name ?? "sequoia"), or put \"macos\" or \"images\" into \(TestSettings.fileName).")
        }
        for case .macOS(let v) in out where TestImage.numbers(v) == nil { throw ViyError(.badRequest, "\"\(v)\" is not a version of macOS.", hint: "Write it as 15 or 15.6; images by name go into --images.") }
        let missing = out.filter { w in !places.contains { w.image($0.images) != nil } }
        guard missing.isEmpty || places.contains(where: { $0.error != nil }) else {
            throw ViyError(.vmNotFound, "There is no \(missing.map(\.description).joined(separator: ", no ")). \(known)", hint: "Make one with: viy image build <name> --ipsw <version> --accessibility")
        }
        // Two wishes may mean one image, whichever Mac takes them.
        var seen: Set<[String?]> = []
        return out.filter { w in
            let all = places.map { w.image($0.images)?.name }
            return all.allSatisfy { $0 == nil } || seen.insert(all).inserted
        }
    }
}

final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ value: T) { self.value = value }
    func with<R>(_ body: (inout T) throws -> R) rethrows -> R { lock.lock(); defer { lock.unlock() }; return try body(&value) }
}
