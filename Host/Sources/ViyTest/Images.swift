import CryptoKit
import Foundation
import ViyCore
import ViyProtocol

/// The image that machines are copied from.
public struct VMImage: Sendable, ExpressibleByStringLiteral {
    let base: String
    private struct Preparation: Sendable { var name: String, inputs: [URL], version: String, network: Bool, steps: @Sendable (VM) async throws -> Void }
    private var preparation: Preparation?
    var preparationName: String? { preparation?.name }

    /// An image of ViyVM, as `viy list` shows it.
    public init(_ name: String) { base = name }
    public init(stringLiteral value: String) { self.init(value) }

    /// The image that VIY_TEST_IMAGE names, so that a CI job runs the same tests on several versions of macOS.
    public static func fromEnvironment(default name: String) -> VMImage {
        let named = ProcessInfo.processInfo.environment["VIY_TEST_IMAGE"] ?? ""
        return VMImage(named.isEmpty ? name : named)
    }

    /// This image after some steps, for example with the application installed. They run once; the result stays on the disk.
    /// It is made anew when the image, the name, the contents of `inputs` or `version` change. A change of the steps themselves is not seen: raise `version` then.
    public func prepared(_ name: String, inputs: [URL] = [], version: Int = 1, network: Bool = false, _ steps: @escaping @Sendable (VM) async throws -> Void) -> VMImage {
        precondition(preparation == nil, "A prepared image can't be prepared once more.")
        var new = self
        new.preparation = Preparation(name: name, inputs: inputs, version: "\(version)", network: network, steps: steps)
        return new
    }

    /// Version of macOS in it, without starting it.
    func os(_ home: Home, _ desk: FarDesk? = nil) throws -> OSVersion {
        let known = if let desk { try (desk.ask(.images).decode() as [TestImage]).first { $0.name == base }?.os } else { try home.open(.images, base).meta.os }
        guard let os = known.flatMap(OSVersion.init) else {
            throw VMTestError(message: "The image \(base) does not say which macOS it has. Start a copy of it once, so that the guest tools tell it, and make the image again.")
        }
        return os
    }

    /// Name of the image to copy; makes the prepared one if it is not there.
    func ready(_ host: Host, _ lock: TestLock) async throws -> String {
        let images = try await blocking { try host.images() }
        guard let image = images.first(where: { $0.name == base }) else {
            throw VMTestError(message: "There is no image \"\(base)\"\(host.desk.map { " on \($0.mac.name)" } ?? ""). There are: \(images.map(\.name).joined(separator: ", ")).")
        }
        guard let p = preparation else { return base }
        let base = base
        let key = try await blocking { try Self.key(image, p.name, p.inputs, p.version) }
        let mark = PreparedMark(image: base, name: p.name, key: key)
        for i in images {
            guard let old = i.prepared, old.image == base, old.name == p.name else { continue }
            if old == mark { return i.name }
            say("the prepared image \(i.name) is out of date, making a new one")
            try await blocking { _ = try host.ask(.deleteImage(name: i.name)) }
        }
        let name = "prepared-\(p.name.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "-" }.joined().prefix(30))-\(key.prefix(8))"
        say("preparing \(name) from the image \(base)")
        let machine = try await Machine.start(base, called: base, network: p.network, host, lock)
        do {
            try await p.steps(machine.vm)
            // Ends what the steps opened: a question about an unsaved document would hold the shutdown.
            try await machine.tidy(nil)
            try await blocking { _ = try host.ask(.prepare(vm: machine.vm.name, image: name, mark: mark)) }
        } catch { await machine.remove(); throw error }
        await machine.remove()
        return name
    }

    static func key(_ image: TestImage, _ name: String, _ inputs: [URL], _ version: String) throws -> String {
        var h = SHA256()
        func add(_ s: String) { h.update(data: Data("\(s.utf8.count):\(s)".utf8)) }
        add(image.name); image.stamp.forEach(add); add(name); add(version)
        for file in inputs {
            guard FileManager.default.fileExists(atPath: file.path) else { throw VMTestError(message: "inputs: \(file.path) is not there. Build the application before the tests.") }
            add(file.lastPathComponent)
            let root = file.resolvingSymlinksInPath()
            let inside = (try? FileManager.default.subpathsOfDirectory(atPath: root.path))?.sorted() ?? []
            for path in [""] + inside {
                let url = path.isEmpty ? root : root.appending(path: path), a = try FileManager.default.attributesOfItem(atPath: url.path)
                add(path); add("\(a[.posixPermissions] ?? 0)")
                switch a[.type] as? FileAttributeType {
                case .typeSymbolicLink?: add(try FileManager.default.destinationOfSymbolicLink(atPath: url.path))
                case .typeRegular?:
                    let f = try FileHandle(forReadingFrom: url)
                    defer { try? f.close() }
                    add("\(a[.size] ?? 0)")
                    while let part = try f.read(upToCount: 1 << 20), !part.isEmpty { h.update(data: part) }
                default: break
                }
            }
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
