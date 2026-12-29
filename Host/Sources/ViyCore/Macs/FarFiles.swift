import Foundation
import ViyProtocol

/// A client names files of its own Mac, and the runner of a VM on another Mac can only reach those there. So they go through a folder over there.
extension SSHLink {
    typealias Answer = (result: JSONValue, data: Data?)

    /// Does a request whose paths are of this Mac; `ask` gives it to the runner.
    func withFiles(_ method: String, _ params: JSONValue, still: () throws -> Void = {}, _ ask: (JSONValue) throws -> Answer) throws -> Answer {
        switch method {
        case "vm.copy": return try copy(params, still, ask)
        case "vm.record_start": return try begin(["mov", "mp4"], params, ask)
        case "vm.net_capture_start": return try begin(["pcap"], params, ask)
        case "vm.record_stop", "vm.net_capture_stop": return try end(ask(params))
        case "vm.update_tools": throw ViyError(.badRequest, "The guest tools come from the Mac where the VM is.", hint: "Run: viy tools update <vm> --mac \(mac.name)")
        default: return try ask(params)
        }
    }

    private func copy(_ params: JSONValue, _ still: () throws -> Void, _ ask: (JSONValue) throws -> Answer) throws -> Answer {
        var r: CopyRequest = try params.decode()
        let here = r.hostPath
        guard here.hasPrefix("/") else { throw ViyError(.badRequest, "Give the whole path on this Mac, not \"\(here)\".") }
        if r.direction == .fromVM { try Transfer.check(here, asked: r.vmPath, replace: r.replace ?? false) }
        let place = try self.place()
        defer { try? run(["macs", "clear", place]) }
        guard r.direction == .fromVM else {
            r.hostPath = try upload(here, to: place, still)
            return try ask(JSONValue(encoding: r))
        }
        // Over there it has a name of ours, and here that of the path that was asked for: neither comes from the VM or from the other Mac.
        r.hostPath = place + "/copy"
        _ = try ask(JSONValue(encoding: r))
        return (try JSONValue(encoding: download(r.hostPath, to: here, asked: r.vmPath, replace: r.replace ?? false, still)), nil)
    }

    /// A new empty folder over there.
    private func place() throws -> String { try (answer(["macs", "place", "--json"]) as [String: String])["path"] ?? { throw ViyError(.internalError, "No folder on \(mac.name).") }() }
    private func upload(_ here: String, to place: String, _ still: () throws -> Void) throws -> String {
        // A wrong path is told before anything travels.
        guard FileManager.default.fileExists(atPath: here) else { throw ViyError(.badRequest, "There is no \(here) on this Mac.") }
        let s = try channel(["macs", "receive", place])
        defer { s.close() }
        return try Transfer.send(here, s, still: still).path
    }
    private func download(_ there: String, to here: String, asked: String, replace: Bool, _ still: () throws -> Void) throws -> Transfer.Sum {
        let s = try channel(["macs", "send", there])
        defer { s.close() }
        return try Transfer.receive(here, asked: asked, replace: replace, s, still: still)
    }

    // MARK: Films and captures: they grow over there, and come here at their end

    /// Where a file goes here, and where that path really led when it was allowed.
    private struct Kept: Codable { var path: String; var place: String? }

    /// Which file here belongs to the one over there. The one who ends a recording may be another process than the one who began it.
    private func memory(_ there: String) -> URL { folder.appending(path: "\(tag)-\(Self.hash([there])).file") }

    private func begin(_ endings: [String], _ params: JSONValue, _ ask: (JSONValue) throws -> Answer) throws -> Answer {
        guard case .object(var o) = params else { return try ask(params) }
        let files = FileManager.default
        if let here = o["path"]?.string {
            // As the runner checks a path of its own Mac.
            guard here.hasPrefix("/") else { throw ViyError(.badRequest, "path must be a whole path on this Mac.") }
            let url = URL(filePath: here)
            guard endings.contains(url.pathExtension.lowercased()) else { throw ViyError(.badRequest, "The file has to end in .\(endings.joined(separator: " or ."))") }
            guard files.fileExists(atPath: url.deletingLastPathComponent().path) else { throw ViyError(.badRequest, "There is no folder \(url.deletingLastPathComponent().path).") }
            guard !files.fileExists(atPath: here) else { throw ViyError(.badRequest, "\(here) exists already.", hint: "Give another name.") }
            let folder = try (answer(["macs", "place", "--recordings", "--json"]) as [String: String])["path"] ?? ""
            let there = "\(folder)/\(UUID().uuidString.prefix(8)).\(url.pathExtension.lowercased())"
            o["path"] = .string(there)
            try JSONEncoder().encode(Kept(path: here, place: HostPath(here).path)).write(to: memory(there))
            do { return renamed(try ask(.object(o)), here) } catch { try? files.removeItem(at: memory(there)); throw error }
        }
        // Without a path it goes into the folder of this Mac, under the name that the runner gives.
        let a = try ask(params)
        return try renamed(a, destination(a.result["path"]?.string ?? "").url.path)
    }

    private func end(_ a: Answer) throws -> Answer {
        guard let there = a.result["path"]?.string else { return a }
        let (here, place) = try destination(there)
        do {
            _ = try download(there, to: here.path, asked: here.path, replace: false) { guard try place == nil || HostPath(here.path).path == place else { throw PolicyErrors.moved(here.path) } }
        } catch let e as ViyError {
            throw ViyError(e.code, "The file did not come from \(mac.name): \(e.message)", hint: "It is still there: \(there)")
        }
        try? FileManager.default.removeItem(at: memory(there)); try? run(["macs", "clear", there])
        return renamed(a, here.path)
    }

    private func destination(_ there: String) throws -> (url: URL, place: String?) {
        if let data = try? Data(contentsOf: memory(there)) {
            // An older ViyVM has kept only the path.
            let known = (try? JSONDecoder().decode(Kept.self, from: data)) ?? Kept(path: String(decoding: data, as: UTF8.self))
            return (URL(filePath: known.path), known.place)
        }
        let folder = Home.current().url.appending(path: "recordings")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (folder.appending(path: (there as NSString).lastPathComponent), nil)
    }

    private func renamed(_ a: Answer, _ path: String) -> Answer {
        guard case .object(var o) = a.result else { return a }
        o["path"] = .string(path)
        return (.object(o), a.data)
    }
}

/// The side of the Mac with the VM.
public enum FarPlaces {
    /// Not in `run`: that is for files of ViyVM itself, and this one is for what clients bring.
    private static func folder(_ home: Home) -> URL { home.url.appending(path: "far") }
    private static func recordings(_ home: Home) -> URL { home.url.appending(path: "recordings") }

    /// A new folder for one copy, or the one for films, which the client empties itself.
    public static func make(_ home: Home, recordings films: Bool) throws -> URL {
        let files = FileManager.default
        if films { try files.createDirectory(at: recordings(home), withIntermediateDirectories: true); return recordings(home) }
        sweep(home)
        let url = folder(home).appending(path: UUID().uuidString)
        try files.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    /// Deletes a folder that `make` made, or a film. Nothing else.
    public static func clear(_ path: String, _ home: Home) throws {
        let url = URL(filePath: path).standardizedFileURL, parent = url.deletingLastPathComponent().path
        let film = parent == recordings(home).standardizedFileURL.path && ["mov", "mp4", "pcap"].contains(url.pathExtension)
        guard film || (parent == folder(home).standardizedFileURL.path && UUID(uuidString: url.lastPathComponent) != nil) else { throw ViyError(.badRequest, "\(path) is not a file for another Mac.") }
        try FileManager.default.removeItem(at: url)
    }

    /// Left by copies whose connection was lost. No copy takes two days.
    static func sweep(_ home: Home, now: Date = Date()) {
        let files = FileManager.default
        for url in (try? files.contentsOfDirectory(at: folder(home), includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let d = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, now.timeIntervalSince(d) > 2 * 86_400 { try? files.removeItem(at: url) }
        }
    }

    /// Runs `body` on frames over standard input and output, which `ssh` carries to the other Mac. `cut` is called when that side is gone, also
    /// while `body` is busy.
    public static func overStandardStreams<T>(cut: @escaping @Sendable () -> Void = {}, _ body: (FrameSocket) throws -> T) throws -> T {
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { throw ViyError(.internalError, "No socket: \(String(cString: strerror(errno)))") }
        let socket = FrameSocket(fd: ends[0]), theirs = ends[1], sent = DispatchSemaphore(value: 0)
        @Sendable func pump(_ from: Int32, _ to: Int32) {
            var b = [UInt8](repeating: 0, count: 64 << 10)
            while true {
                let n = read(from, &b, b.count)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return }
                var done = 0
                while done < n { let w = write(to, Array(b[done..<n]), n - done); if w > 0 { done += w } else if errno != EINTR { return } }
            }
        }
        Thread.detachNewThread { pump(STDIN_FILENO, theirs); shutdown(theirs, SHUT_WR); cut() }
        Thread.detachNewThread { pump(theirs, STDOUT_FILENO); shutdown(theirs, SHUT_RD); sent.signal() }
        // Everything has to be on its way before this process ends.
        defer { socket.close(); sent.wait() }
        return try body(socket)
    }
}
