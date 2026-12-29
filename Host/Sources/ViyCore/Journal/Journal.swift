import Foundation
import ViyProtocol

/// Writes a journal: a file with a line for each thing that was done. It lies outside the folder of the VM, because it is still wanted when the VM is deleted.
/// What can't be written is not written: no work ever fails or waits because of its journal.
public final class Journal: @unchecked Sendable {
    /// Older ones are deleted, and the oldest when all together are bigger.
    static let days = 30.0, limit = 200 << 20

    private let folder: URL
    private let queue = DispatchQueue(label: "com.machscout.viyvm.journal")
    // Only on the queue.
    private var head: JournalHead
    private var file: Int32?, path: URL?
    private var broken = false

    public init(_ head: JournalHead, home: Home) { self.head = head; folder = home.journalFolder }
    deinit { if let file { Darwin.close(file) } }

    /// The program of an agent tells its name after the journal was made, and before its first call.
    public func set(program: String) { queue.async { if self.file == nil { self.head.program = program } } }

    public func add(_ entry: JournalEntry) { queue.async { self.write(entry) } }

    /// Returns when everything is written.
    public func flush() { queue.sync {} }

    /// To read what has been written so far; nil when nothing was.
    public func read() throws -> JournalFile? { try queue.sync { path }.map(JournalFile.init) }

    /// The file is made only for the first entry: most agents that know the MCP server never use it.
    private func write(_ entry: JournalEntry) {
        guard !broken else { return }
        do {
            if file == nil { file = try open() }
            try line(entry)
        } catch {
            broken = true
            // The older `write(_:)` ends the process when the disk with the log is gone too.
            try? FileHandle.standardError.write(contentsOf: Data("the journal can't be written: \(error)\n".utf8))
        }
    }

    private func open() throws -> Int32 {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        Self.sweep(folder)
        let name = "\(Self.stamp(head.began))-\(head.vm ?? head.client ?? "x")"
        for n in 1...99 {
            let path = folder.appending(path: n == 1 ? "\(name).jsonl" : "\(name)-\(n).jsonl").path
            let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_APPEND | O_CLOEXEC, 0o600)
            if fd >= 0 { file = fd; self.path = URL(filePath: path); try line(head); return fd }
            guard errno == EEXIST else { break }
        }
        throw ViyError(.internalError, "\(folder.path): \(String(cString: strerror(errno)))")
    }

    private func line(_ value: some Encodable) throws {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try e.encode(value) + Data("\n".utf8)
        guard data.withUnsafeBytes({ Darwin.write(file!, $0.baseAddress, $0.count) }) == data.count else { throw ViyError(.internalError, String(cString: strerror(errno))) }
    }

    /// `2026-12-25T185403Z`, so that files sort by time.
    static func stamp(_ t: Double) -> String { Date(timeIntervalSince1970: t).formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted)) + "Z" }

    static func sweep(_ folder: URL, now: Date = Date(), days: Double = days, limit: Int = limit) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let all = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []).filter { $0.pathExtension == "jsonl" }.compactMap { url -> (url: URL, date: Date, size: Int)? in
            guard let v = try? url.resourceValues(forKeys: keys), let d = v.contentModificationDate else { return nil }
            return (url, d, v.fileSize ?? 0)
        }.sorted { $0.date > $1.date }
        var sum = 0
        for f in all {
            sum += f.size
            if sum > limit || now.timeIntervalSince(f.date) > days * 86_400 { try? FileManager.default.removeItem(at: f.url) }
        }
    }
}

/// A journal to read.
public struct JournalFile: Sendable, Equatable {
    public let url: URL
    public let head: JournalHead

    public init(_ url: URL) throws {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        var data = Data()
        while !data.contains(10), let part = try f.read(upToCount: 4096), !part.isEmpty { data += part }
        self.url = url
        do { head = try JSONDecoder().decode(JournalHead.self, from: data.prefix { $0 != 10 }) } catch { throw ViyError(.badRequest, "\(url.path) is not a journal of ViyVM.") }
    }

    public func entries() throws -> [JournalEntry] { var start: UInt64 = 0; return try entries(after: &start) }

    /// Those that came after `offset`, which moves on; it begins with 0. A line that is not whole, because it is being written or a crash cut it off, is left out.
    public func entries(after offset: inout UInt64) throws -> [JournalEntry] {
        let f = try FileHandle(forReadingFrom: url), d = JSONDecoder(), first = offset == 0
        defer { try? f.close() }
        try f.seek(toOffset: offset)
        let data = try f.readToEnd() ?? Data()
        guard let end = data.lastIndex(of: 10) else { return [] }
        offset += UInt64(end + 1)
        return data[...end].split(separator: 10).dropFirst(first ? 1 : 0).compactMap { try? d.decode(JournalEntry.self, from: $0) }
    }
}

extension Home {
    public var journalFolder: URL { url.appending(path: "journal") }

    /// The newest first; `of` is a VM or an agent.
    public func journals(of name: String? = nil) -> [JournalFile] {
        let files = (try? FileManager.default.contentsOfDirectory(at: journalFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "jsonl" }.compactMap { try? JournalFile($0) }.filter { name == nil || $0.head.vm == name || $0.head.client == name }.sorted { ($0.head.began, $0.url.path) > ($1.head.began, $1.url.path) }
    }
    /// How often the VM had been started before this run since it was made; nil when it is gone and nobody knows.
    public func runs(before f: JournalFile) -> Int? {
        guard let vm = f.head.vm, let made = try? open(.vms, vm).meta.createdAt?.timeIntervalSince1970 else { return nil }
        return journals(of: vm).count { $0.head.began >= made && $0.head.began < f.head.began }
    }
}
