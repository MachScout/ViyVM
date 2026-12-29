import CryptoKit
import Foundation

/// Port of the runner for transfers. Each has a connection of its own, so a big file never holds up events and commands.
public let transferPort: UInt32 = 51901

/// One file or folder over a connection: a header, the content, its checksum, and the receiver's answer.
/// Both the runner and the guest use it, in either role.
public enum Transfer {
    public enum Kind: String, Codable, Sendable { case file, tree }
    public struct Sum: Codable, Equatable, Sendable {
        public var kind: Kind
        /// Bytes on the wire; for a folder those of its archive.
        public var bytes: Int64
        public var sha256: String
        /// Where it is now.
        public var path: String
    }

    private struct Header: Codable { var kind: Kind; var name: String; var mode: UInt16 }
    private struct End: Codable { var bytes: Int64; var sha256: String }
    private struct Answer: Codable { var path: String }
    /// Either the value or why there is none.
    private struct Part<T: Codable>: Codable { var value: T?; var error: ViyError? }

    // MARK: Sending

    /// `still` is asked right before and after the path is opened, and throws when it no longer leads where it led when it was allowed.
    public static func send(_ path: String, _ s: FrameSocket, still: () throws -> Void = {}) throws -> Sum {
        do { return try reallySend(path, s, still) } catch let e as ViyError {
            try? put(Part<Header>(error: e), s); throw e
        } catch is FrameSocket.Failure {
            // A receiver that gives up in the middle says why before it closes the connection.
            s.setReceiveTimeout(seconds: 2)
            do { let _: Answer = try get(s) } catch let e as ViyError { throw e } catch {}
            throw broken
        }
    }

    private static func reallySend(_ path: String, _ s: FrameSocket, _ still: () throws -> Void) throws -> Sum {
        try still()
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw failed("read", path) }
        let type = info.st_mode & S_IFMT
        guard type == S_IFREG || type == S_IFDIR else { throw ViyError(.badRequest, "\(path) is neither a file nor a folder.") }
        // The name is that of the path that was asked for, also when it is a link.
        let name = URL(fileURLWithPath: path).standardizedFileURL.lastPathComponent
        let kind: Kind = type == S_IFREG ? .file : .tree
        var hash = SHA256(), bytes: Int64 = 0
        func pump(_ h: FileHandle) throws {
            while true {
                let part: Data
                do { part = try h.read(upToCount: Frame.maxChunk) ?? Data() } catch { throw failed("read", path, error) }
                if part.isEmpty { return }
                hash.update(data: part); bytes += Int64(part.count)
                try s.send([.chunk(stream: 0, part)])
            }
        }
        if kind == .file {
            guard let h = FileHandle(forReadingAtPath: url.path) else { throw failed("read", path) }
            defer { try? h.close() }
            try still()
            try put(Part(value: Header(kind: kind, name: name, mode: info.st_mode & 0o777)), s)
            try pump(h)
        } else {
            try put(Part(value: Header(kind: kind, name: name, mode: 0o755)), s)
            // tar keeps links, permissions and attributes, which signatures of applications need.
            let tar = Tar(["-cf", "-", "-C", url.path, "."], output: true)
            try tar.start()
            do { try pump(tar.pipe.fileHandleForReading) } catch { tar.stop(); throw error }
            try tar.finish("read", path)
        }
        try s.send([.chunk(stream: 0, Data())])
        try put(Part(value: End(bytes: bytes, sha256: hex(hash))), s)
        let answer: Answer = try get(s)
        return Sum(kind: kind, bytes: bytes, sha256: hex(hash), path: answer.path)
    }

    // MARK: Receiving

    /// `to` is the new path; an existing folder, or a path that ends with a slash, gets the thing under its own name.
    /// Nothing is visible at the path until all of it has arrived.
    /// `asked` is the path in the VM that was asked for. The copy is named after it and never as the VM says, which could make `.zshenv` of
    /// a `report.txt`. Nil where the sender may name it: it is `viy` of the person then.
    /// `still` is asked before anything is written and before it gets its place; see `send`.
    public static func receive(_ to: String, asked: String?, replace: Bool, _ s: FrameSocket, still: () throws -> Void = {}) throws -> Sum {
        do {
            let sum = try reallyReceive(to, asked, replace: replace, s, still)
            try put(Part(value: Answer(path: sum.path)), s)
            return sum
        } catch let e as ViyError {
            try? put(Part<Answer>(error: e), s); throw e
        } catch is FrameSocket.Failure { throw broken } catch let e as FrameError { throw ViyError(.internalError, "Bad data in the transfer: \(e)") }
    }

    /// The last part of a path in a VM. Nil when only the VM can tell it, as for `~/`.
    static func name(of path: String) -> String? {
        // The kernel divides a path at the byte. For Swift a slash with an accent after it is another Character.
        let parts = path.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }.filter { $0 != "." }
        guard let last = parts.last, last != "..", !(parts == ["~"] && path.utf8.starts(with: "~/".utf8)), !last.utf8.contains(0) else { return nil }
        return last
    }

    /// Whether a folder here is the one that a copy may take the place of: it has the name of what was asked for. Any other gets the copy inside.
    /// It must not hang on what the VM sends: a folder in the place of the file that was asked for would replace the whole folder of the person.
    private static func isNamed(_ to: String, _ asked: String) -> Bool { name(of: to).map { $0 == name(of: asked) } ?? false }

    private static let nameless = ViyError(.badRequest, "Give the whole path of the copy.")

    /// Refuses what `receive` could give no name, before the VM is asked: it would first read the whole home folder, and wait there at a
    /// question of macOS.
    public static func check(_ to: String, asked: String, replace: Bool) throws {
        var folder: ObjCBool = false
        let isFolder = FileManager.default.fileExists(atPath: to, isDirectory: &folder) && folder.boolValue
        if to.hasSuffix("/") || isFolder && !(replace && isNamed(to, asked)), name(of: asked) == nil { throw nameless }
    }

    private static func reallyReceive(_ to: String, _ asked: String?, replace: Bool, _ s: FrameSocket, _ still: () throws -> Void) throws -> Sum {
        let header: Header = try get(s)
        try still()
        let files = FileManager.default
        var target = URL(fileURLWithPath: to), folder: ObjCBool = false
        if to.hasSuffix("/") || (files.fileExists(atPath: target.path, isDirectory: &folder) && folder.boolValue && !(replace && header.kind == .tree && asked.map { isNamed(to, $0) } != false)) {
            guard let name = name(of: asked ?? header.name), asked != nil || name == header.name else { throw nameless }
            target.appendPathComponent(name)
        }
        let parent = target.deletingLastPathComponent()
        guard files.fileExists(atPath: parent.path, isDirectory: &folder), folder.boolValue else { throw ViyError(.badRequest, "There is no folder \(parent.path).") }
        var old = stat()
        let exists = lstat(target.path, &old) == 0
        if exists, !replace { throw ViyError(.badRequest, "\(target.path) already exists.", hint: "Ask to replace it, or choose another name.") }
        if exists, header.kind == .file, old.st_mode & S_IFMT == S_IFDIR { throw ViyError(.badRequest, "\(target.path) is a folder.") }

        let temporary = parent.appendingPathComponent(".viy-\(UUID().uuidString)")
        defer { remove(temporary) }
        var hash = SHA256(), bytes: Int64 = 0
        func pump(_ write: (Data) throws -> Void) throws {
            while true {
                guard let frame = try s.receive() else { throw broken }
                switch frame {
                case .chunk(_, let part):
                    if part.isEmpty { return }
                    hash.update(data: part); bytes += Int64(part.count)
                    try write(part)
                case .json(let d): throw (try? JSONDecoder().decode(Part<Header>.self, from: d))?.error ?? broken
                }
            }
        }
        if header.kind == .file {
            let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw failed("write", target.path) }
            defer { close(fd) }
            try pump { part in
                try part.withUnsafeBytes { b in
                    var done = 0
                    while done < b.count {
                        let n = Darwin.write(fd, b.baseAddress! + done, b.count - done)
                        if n > 0 { done += n } else if errno != EINTR { throw failed("write", target.path) }
                    }
                }
            }
            guard fchmod(fd, header.mode & 0o777) == 0 else { throw failed("write", target.path) }
        } else {
            do { try files.createDirectory(at: temporary, withIntermediateDirectories: false) } catch { throw failed("write", target.path, error) }
            // Without -P tar refuses absolute paths, "..", and writing through links.
            let tar = Tar(["-xf", "-", "-C", temporary.path], output: false)
            try tar.start()
            var stopped = false
            do {
                try pump { part in
                    // tar that gave up says why itself.
                    if !stopped { do { try tar.pipe.fileHandleForWriting.write(contentsOf: part) } catch { stopped = true } }
                }
            } catch { tar.stop(); throw error }
            try? tar.pipe.fileHandleForWriting.close()
            try tar.finish("write", target.path)
            // ~/Documents and its like have a rule that nobody may delete them, and tar brings it along. The copy could not get its place then,
            // nor could a person throw it away.
            allowDeleting(temporary.path)
        }
        let end: End = try get(s)
        guard end.bytes == bytes, end.sha256 == hex(hash) else { throw ViyError(.internalError, "The copy differs from the original.", hint: "Try again.") }
        try still()

        if header.kind == .tree, exists {
            // Folders can't be replaced in one step; the old one comes back if the new one can't take its place.
            let aside = parent.appendingPathComponent(".viy-old-\(UUID().uuidString)")
            guard rename(target.path, aside.path) == 0 else {
                // So it is with what an installer has put into /Applications: a user may write there, but not move a folder of root.
                let foreign = errno == EACCES, e = failed("replace", target.path)
                throw foreign ? ViyError(e.code, e.message, hint: "It belongs to another user. Remove it as root first.") : e
            }
            guard rename(temporary.path, target.path) == 0 else { let e = failed("write", target.path); rename(aside.path, target.path); throw e }
            remove(aside)
        } else {
            guard rename(temporary.path, target.path) == 0 else { throw failed("write", target.path) }
        }
        return Sum(kind: header.kind, bytes: bytes, sha256: hex(hash), path: target.path)
    }

    // MARK: Pieces

    public static let broken = ViyError(.internalError, "The transfer was interrupted.", hint: "Try again.")

    private static func failed(_ what: String, _ path: String, _ error: (any Error)? = nil) -> ViyError {
        let why = error.map { ($0 as NSError).localizedDescription } ?? String(cString: strerror(errno))
        return ViyError(.badRequest, "Can't \(what) \(path): \(why)")
    }

    /// Takes "everyone deny delete", the protection of macOS, out of the access rules of one file or folder, never of what a link leads to.
    /// Rules for others stay.
    private static func allowDeleting(_ path: String) {
        guard let acl = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?, which = ACL_FIRST_ENTRY.rawValue, changed = false
        while acl_get_entry(acl, which, &entry) == 0, let e = entry {
            which = ACL_NEXT_ENTRY.rawValue
            var tag = ACL_UNDEFINED_TAG, mask: acl_permset_mask_t = 0
            guard acl_get_tag_type(e, &tag) == 0, tag == ACL_EXTENDED_DENY, isEveryone(e), acl_get_permset_mask_np(e, &mask) == 0 else { continue }
            let rest = mask & ~acl_permset_mask_t(ACL_DELETE.rawValue)
            if rest == mask { continue }
            changed = true
            // After an entry is gone the others may have moved.
            if rest == 0 { acl_delete_entry(acl, e); which = ACL_FIRST_ENTRY.rawValue } else { acl_set_permset_mask_np(e, rest) }
        }
        if changed { acl_set_link_np(path, ACL_TYPE_EXTENDED, acl) }
    }

    private static func isEveryone(_ e: acl_entry_t) -> Bool {
        guard let who = acl_get_qualifier(e) else { return false }
        defer { acl_free(who) }
        // The group "everyone", the same on every Mac.
        return UUID(uuid: who.loadUnaligned(as: uuid_t.self)) == UUID(uuidString: "ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C")
    }

    /// Removes a folder of ours also when something in it may not be deleted.
    private static func remove(_ url: URL) {
        let files = FileManager.default
        if (try? files.removeItem(at: url)) != nil { return }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return }
        allowDeleting(url.path)
        // It does not go into links.
        for case let item as URL in files.enumerator(at: url, includingPropertiesForKeys: nil) ?? .init() {
            // A file with another name outside has the same rules there, and they are not ours to change.
            guard lstat(item.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR || info.st_nlink == 1 else { continue }
            allowDeleting(item.path)
        }
        try? files.removeItem(at: url)
    }

    private static func hex(_ h: SHA256) -> String { h.finalize().map { String(format: "%02x", $0) }.joined() }
    private static func put(_ v: some Encodable, _ s: FrameSocket) throws { try s.send([.json(try JSONEncoder().encode(v))]) }
    private static func get<T: Codable>(_ s: FrameSocket) throws -> T {
        guard case .json(let d)? = try s.receive(), let p = try? JSONDecoder().decode(Part<T>.self, from: d) else { throw broken }
        if let e = p.error { throw e }
        guard let v = p.value else { throw broken }
        return v
    }

    private final class Tar {
        let pipe = Pipe()
        private let process = Process(), errors = Pipe()
        init(_ arguments: [String], output: Bool) {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar"); process.arguments = arguments; process.standardError = errors
            if output { process.standardOutput = pipe; process.standardInput = FileHandle.nullDevice } else { process.standardInput = pipe; process.standardOutput = FileHandle.nullDevice }
        }
        func start() throws {
            // A tar that ends early must not end us with a signal.
            _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            do { try process.run() } catch { throw ViyError(.internalError, "Can't run tar: \(error.localizedDescription)") }
        }
        func stop() { process.terminate(); process.waitUntilExit() }
        func finish(_ what: String, _ path: String) throws {
            let text = String(decoding: (try? errors.fileHandleForReading.read(upToCount: 4096)) ?? Data(), as: UTF8.self)
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw ViyError(.badRequest, "Can't \(what) \(path): \(text.split(separator: "\n").first ?? "tar failed")") }
        }
    }
}

// MARK: Requests

/// To the runner: copies between this Mac and the VM.
public struct CopyRequest: Codable, Sendable {
    public enum Direction: String, Codable, Sendable { case toVM = "to_vm", fromVM = "from_vm" }
    public var direction: Direction
    public var hostPath, vmPath: String
    public var replace: Bool?
    public init(direction: Direction, hostPath: String, vmPath: String, replace: Bool? = nil) { self.direction = direction; self.hostPath = hostPath; self.vmPath = vmPath; self.replace = replace }
}

/// To the guest: connect to `transferPort`, name the token, and send or receive.
public struct TransferRequest: Codable, Sendable {
    public var token: String
    public var receive: Bool
    public var path: String
    public var replace: Bool
    public init(token: String, receive: Bool, path: String, replace: Bool) { self.token = token; self.receive = receive; self.path = path; self.replace = replace }
}

public struct ExecRequest: Codable, Sendable {
    /// Program with its full path, and its arguments.
    public var command: [String]?
    /// Or a line for the shell.
    public var shell: String?
    /// Seconds; 30 without it, at most 600. In the background there is no limit without it.
    public var timeout: Double?
    /// Answers at once with a `CommandState`, and the command goes on.
    public var background: Bool?
    /// A command in the background: tells its state, or ends it with `stop`. Then nothing else is given.
    public var id: String?
    public var stop: Bool?
    /// As root instead of the user at the screen, and outside of their session.
    public var root: Bool?
    /// From the runner to the guest: `exec.end_waiting` with this as the id ends the command when it waits for an answer of macOS.
    public var key: String?
    /// Arguments and variables in `command` may hold secrets: journals and questions get `told` instead. Only in the background.
    public var secret: Bool?
    /// Seconds that a command in the background may be given.
    public static let longest = 86_400.0
    public init(command: [String]? = nil, shell: String? = nil, timeout: Double? = nil, background: Bool? = nil, id: String? = nil, stop: Bool? = nil, root: Bool? = nil, secret: Bool? = nil) {
        self.secret = secret; self.root = root; self.command = command; self.shell = shell; self.timeout = timeout; self.background = background; self.id = id; self.stop = stop
    }
    /// Only looks at a command, so nothing changes in the VM.
    public var looks: Bool { id != nil && stop != true }

    /// The runner's method for it. The runner of a VM outlives an update of viy, and one that knows only `vm.exec` would leave out
    /// what is new without a word: a command for root would run as the user. A method that it does not know is an error.
    public var method: String { id != nil ? "vm.exec_look" : background == true ? (secret == true ? "vm.exec_secret" : "vm.exec_start") : root == true ? "vm.exec_root" : "vm.exec" }
    public static let methods: Set = ["vm.exec", "vm.exec_look", "vm.exec_start", "vm.exec_secret", "vm.exec_root"]
}

/// A command in the background, running or ended.
public struct CommandState: Codable, Equatable, Sendable {
    public var id: String
    public var running: Bool
    /// Seconds since it began, or how long it ran.
    public var seconds: Double
    /// As in `ExecResult`; nil while it runs.
    public var status: Int32?
    public var output, errors: String
    /// Not all of the output is here: the middle was dropped, or only the end was asked for.
    public var truncated: Bool
    /// Why it was ended before its own end.
    public var timedOut, stopped: Bool?
    /// Whether the text that was asked for has come.
    public var found: Bool?
    /// As in `ExecResult`, but it still runs and waits.
    public var asked, hint: String?
    public init(id: String, running: Bool, seconds: Double, status: Int32? = nil, output: String = "", errors: String = "", truncated: Bool = false, timedOut: Bool? = nil, stopped: Bool? = nil, found: Bool? = nil) {
        self.id = id; self.running = running; self.seconds = seconds; self.status = status; self.output = output; self.errors = errors
        self.truncated = truncated; self.timedOut = timedOut; self.stopped = stopped; self.found = found
    }
}

/// To the guest, about a command in the background.
public struct CommandRequest: Codable, Sendable {
    public var id: String
    public var stop: Bool?
    /// Tell whether the output has had this in it, whatever the case. Once it had, it stays so.
    public var text: String?
    /// Only so many characters from the end of each output.
    public var tail: Int?
    public init(id: String, stop: Bool? = nil, text: String? = nil, tail: Int? = nil) { self.id = id; self.stop = stop; self.text = text; self.tail = tail }
}

/// So many commands run in the background at once, and so many are remembered after their end.
public enum CommandLimits { public static let running = 16, ended = 20 }

public struct ExecResult: Codable, Equatable, Sendable {
    /// Exit code, or 128 and the number of the signal.
    public var status: Int32
    public var output, errors: String
    /// Longer output than what is here was cut.
    public var truncated: Bool
    public var timedOut: Bool
    /// The question of macOS that the command waited for: whether the guest tools may do what it wants. Then it was ended before its time.
    public var asked: String?
    /// What to do then, or when macOS seems to have refused something to the command without a question. After a time limit also the question that is on
    /// the screen, when nothing shows that this command waited for it.
    public var hint: String?
    public init(status: Int32, output: String, errors: String, truncated: Bool = false, timedOut: Bool = false) {
        self.status = status; self.output = output; self.errors = errors; self.truncated = truncated; self.timedOut = timedOut
    }
}

/// `pasteboard.put`: the text for the next Cmd+V. The answer tells whether somebody read it at once, before any key was pressed.
public struct PasteRequest: Codable, Sendable { public var text: String; public init(text: String) { self.text = text } }
public struct PasteReady: Codable, Sendable {
    /// Then it can't be told when the application reads it.
    public var watched: Bool
    public init(watched: Bool) { self.watched = watched }
}
/// `pasteboard.restore`: gives back what was there, as soon as the text was read or after so many seconds.
public struct PasteEnd: Codable, Sendable { public var within: Double; public init(within: Double) { self.within = within } }
public struct PasteResult: Codable, Sendable {
    /// Nil when it can't be told.
    public var taken: Bool?
    /// False when the pasteboard holds something else by now, or what was there could not be read.
    public var restored: Bool
    public init(taken: Bool?, restored: Bool) { self.taken = taken; self.restored = restored }
}
