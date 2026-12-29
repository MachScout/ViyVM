import CryptoKit
import Foundation
import ViyCore
import ViyProtocol
import Virtualization

/// A version of macOS that ViyVM knows how to get. Addresses and sums are Apple's; both were checked by a real download.
public struct Release: Codable, Sendable, Equatable {
    public var version, build: String
    public var size: Int64
    /// Nil for one that is newer than this program: Apple's installer checks the file itself then.
    public var sha256: String?
    public var url: URL
    /// The hardware model that it asks for: 1 for old systems, which run on no other.
    public var model: Int?
    public var file: String { url.lastPathComponent }

    public static let all: [Release] = {
        // Part of the program, and read by a test.
        try! JSONDecoder().decode([Release].self, from: Data(PackageResources.catalog_json))
    }()

    /// `13.6`, `27` (the latest 27) or a build number.
    public static func find(_ name: String, in all: [Release] = all) throws -> Release {
        if let exact = all.first(where: { $0.version == name || $0.build.lowercased() == name.lowercased() }) { return exact }
        let newer = all.filter { $0.version.hasPrefix(name + ".") }.max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }
        guard let newer else {
            throw ViyError(.badRequest, "ViyVM does not know macOS \"\(name)\".", hint: "It knows \(all.map(\.version).joined(separator: ", ")). For another one give the path of its .ipsw file.")
        }
        return newer
    }

    /// The newest one that this Mac can run in a VM. Asks Apple; downloads nothing.
    public static func latest() throws -> Release {
        let answer = Answer<Release>()
        VZMacOSRestoreImage.fetchLatestSupported { r in
            answer.give(Result {
                let i = try r.get(), v = i.operatingSystemVersion
                return Release(version: Self.words(v), build: i.buildVersion, size: 0, sha256: nil, url: i.url, model: i.mostFeaturefulSupportedConfiguration.flatMap { MachineIdentity.modelVersion($0.hardwareModel.dataRepresentation) })
            })
        }
        func no(_ why: String) -> ViyError { ViyError(.internalError, "Can't ask Apple for the latest macOS: \(why)", hint: "Check the network, or choose a known version or an .ipsw file.") }
        var found: Release
        do { found = try answer.wait() } catch { throw no(error.localizedDescription) }
        // The same one from the list has a sum to check.
        if let known = all.first(where: { $0.build == found.build }) { return known }
        guard found.url.scheme == "https" else { throw no("the address \(found.url) is not safe.") }
        var request = URLRequest(url: found.url, timeoutInterval: 15); request.httpMethod = "HEAD"
        let size = Answer<Int64>()
        URLSession(configuration: .ephemeral).dataTask(with: request) { _, r, e in
            size.give(e.map { .failure($0) } ?? .success((r as? HTTPURLResponse)?.statusCode == 200 ? r?.expectedContentLength ?? 0 : 0))
        }.resume()
        do { found.size = try size.wait() } catch { throw no(error.localizedDescription) }
        guard found.size > 1_000_000_000 else { throw no("it did not say how big the file is.") }
        return found
    }
    static func words(_ v: OperatingSystemVersion) -> String { "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "") }

    /// The file in `ipsw/`, in whatever folder it is there.
    public func local(_ home: Home) -> URL? {
        let root = home.url.appending(path: "ipsw"), files = FileManager.default
        let folders = [root] + ((try? files.contentsOfDirectory(atPath: root.path)) ?? []).map { root.appending(path: $0) }
        return folders.map { $0.appending(path: file) }.first { (try? files.attributesOfItem(atPath: $0.path)[.size] as? Int64) == size }
    }

    /// Gives the checked file, and downloads it if it is not there.
    public func fetch(_ home: Home, session: URLSessionConfiguration = .ephemeral, note: (String) -> Void = { _ in }, progress: @escaping @Sendable (Double) -> Void = { _ in }) throws -> URL {
        let files = FileManager.default
        if let have = local(home) {
            guard let sha256 else { return have }
            let sums = have.deletingLastPathComponent().appending(path: "sha256.txt")
            if let text = try? String(contentsOf: sums, encoding: .utf8), text.split(separator: "\n").contains(where: { $0.lowercased().hasPrefix(sha256) && $0.hasSuffix(file) }) { return have }
            note("checking \(file)")
            guard try Self.sum(have, progress) == sha256 else { throw ViyError(.badRequest, "\(have.path) is damaged: its SHA-256 is not Apple's.", hint: "Delete the file and run the command again.") }
            try "\(sha256)  \(file)\n".write(to: sums, atomically: true, encoding: .utf8)
            return have
        }
        let folder = home.url.appending(path: "ipsw/\(version)-\(build)"), partial = folder.appending(path: file + ".partial")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let have = (try? files.attributesOfItem(atPath: partial.path)[.size] as? Int64) ?? 0
        try needRoom(size - have, at: folder, what: file)
        note("downloading \(file), \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)), from \(url.host() ?? "")")
        try Download(url: url, to: partial, size: size, session: session, progress: progress).run()
        if let sha256 {
            note("checking \(file)")
            guard try Self.sum(partial, progress) == sha256 else {
                try? files.removeItem(at: partial)
                throw ViyError(.badRequest, "The downloaded \(file) is damaged: its SHA-256 is not the expected one.", hint: "It was deleted. Run the command again.")
            }
        }
        let done = folder.appending(path: file)
        try files.moveItem(at: partial, to: done)
        if let sha256 { try "\(sha256)  \(file)\n".write(to: folder.appending(path: "sha256.txt"), atomically: true, encoding: .utf8) }
        return done
    }

    static func sum(_ file: URL, _ progress: (Double) -> Void = { _ in }) throws -> String {
        let h = try FileHandle(forReadingFrom: file); defer { try? h.close() }
        let all = Double(max(1, try h.seekToEnd())); try h.seek(toOffset: 0)
        var hash = SHA256(), done = 0.0
        while true {
            let count = try autoreleasepool { () -> Int in
                guard let part = try h.read(upToCount: 8 << 20), !part.isEmpty else { return 0 }
                hash.update(data: part); return part.count
            }
            if count == 0 { break }
            done += Double(count); progress(done / all)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

func needRoom(_ bytes: Int64, at folder: URL, what: String) throws {
    let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity.map(Int64.init) ?? .max
    guard free > bytes else {
        let f = { (n: Int64) in ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
        throw ViyError(.badRequest, "Not enough room for \(what): it needs \(f(bytes)), and \(f(free)) are free.", hint: "Free some, or choose another folder: viy config home <folder>")
    }
}

/// One file, going on from where an earlier try ended.
final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL, file: URL, size: Int64, configuration: URLSessionConfiguration, progress: @Sendable (Double) -> Void
    private let tries: Int, pause: Double
    // Used by the session's queue, and by `run` when the session is over.
    private var handle: FileHandle?, have: Int64 = 0, failure: ViyError?, network: (any Error)?
    private let done = DispatchSemaphore(value: 0)

    init(url: URL, to file: URL, size: Int64, session: URLSessionConfiguration, tries: Int = 5, pause: Double = 3, progress: @escaping @Sendable (Double) -> Void) {
        self.url = url; self.file = file; self.size = size; configuration = session; self.tries = tries; self.pause = pause; self.progress = progress
    }

    func run() throws {
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let h = try FileHandle(forWritingTo: file); handle = h; defer { try? h.close() }
        var left = tries
        while true {
            have = Int64(try h.seekToEnd())
            if have > size { try h.truncate(atOffset: 0); have = 0 }
            if have == size { return }
            let before = have
            network = nil
            var request = URLRequest(url: url); request.timeoutInterval = 60
            if have > 0 { request.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            session.dataTask(with: request).resume()
            done.wait(); session.finishTasksAndInvalidate()
            if let failure { throw failure }
            if have == size { return }
            // A connection that brings something may break as often as it likes.
            left = have > before ? tries : left - 1
            guard left > 0 else {
                throw ViyError(.internalError, "The download stopped at \(have * 100 / size)%: \(network?.localizedDescription ?? "the server closed the connection").", hint: "Run the command again; it goes on from there.")
            }
            Thread.sleep(forTimeInterval: pause)
        }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            switch code {
            case 206: break
            // The server sends all of it, whatever was asked.
            case 200: try handle?.truncate(atOffset: 0); have = 0
            case 500...: return completionHandler(.cancel)
            default: failure = ViyError(.internalError, "The server refused the file: HTTP \(code)."); return completionHandler(.cancel)
            }
            completionHandler(.allow)
        } catch { failure = ViyError(.internalError, "Can't write \(file.path): \(error.localizedDescription)"); completionHandler(.cancel) }
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do { try handle?.write(contentsOf: data) } catch { failure = ViyError(.internalError, "Can't write \(file.path): \(error.localizedDescription)"); dataTask.cancel(); return }
        have += Int64(data.count); progress(Double(have) / Double(size))
        if have > size { failure = ViyError(.internalError, "The server sent more than the file has."); dataTask.cancel() }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) { network = error; done.signal() }
}
