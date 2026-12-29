import Foundation
import Synchronization
import ViyProtocol

/// The `ssh` of macOS to another Mac, with the person's own configuration and keys. It never asks for anything.
///
/// There is one connection for each Mac. All programs of this user share it, so a command costs no new login, and it ends after ten
/// minutes without use. The sockets of VMs are forwarded through it. What it needs lies in a folder that only this user can open.
public struct SSHLink: Sendable {
    public let mac: Mac
    /// Beside `mac`, in names of files.
    let tag: String
    let folder: URL
    /// Who asks, for the journals over there; such as `mcp-4711`.
    let client: String?

    /// For all together: getting there, logging in, and starting `viy`.
    static let patience = 25.0

    public init(_ mac: Mac, client: String? = nil) {
        self.mac = mac; self.client = client
        folder = Self.temporary.appending(path: "viy/ssh")
        tag = Self.hash([Self.program, mac.host, mac.viy ?? ""])
    }

    /// Paths of sockets take 103 characters, and `ssh` puts 17 more after the name while it makes one, so a long folder of a program is not used.
    private static let temporary: URL = {
        let usual = FileManager.default.temporaryDirectory
        guard usual.path.utf8.count > 55 else { return usual }
        var own = [UInt8](repeating: 0, count: 1024)
        let n = own.withUnsafeMutableBytes { confstr(_CS_DARWIN_USER_TEMP_DIR, $0.baseAddress!.assumingMemoryBound(to: CChar.self), $0.count) }
        return n > 1 ? URL(filePath: String(decoding: own.prefix(n - 1), as: UTF8.self)) : usual
    }()

    /// Debug builds take another program from VIY_SSH: there is not always a second Mac to try things on.
    static var program: String {
        #if DEBUG
        if let p = ProcessInfo.processInfo.environment["VIY_SSH"], !p.isEmpty { return p }
        #endif
        return "/usr/bin/ssh"
    }

    static func hash(_ words: [String]) -> String {
        String(words.joined(separator: "\0").utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }, radix: 36)
    }

    // MARK: What ssh is told

    /// `RemoteCommand` and `RequestTTY` of the person's configuration are for their own logins.
    private var options: [String] {
        let control = folder.appending(path: tag).path.replacing("%", with: "%%")
        return ["BatchMode=yes", "ConnectTimeout=10", "ServerAliveInterval=5", "ServerAliveCountMax=3", "ForwardAgent=no", "ForwardX11=no", "RemoteCommand=none", "RequestTTY=no",
                "StreamLocalBindUnlink=yes", "LogLevel=ERROR", "ControlPath=\"\(control)\""].flatMap { ["-o", $0] }
    }
    /// A session on the shared connection.
    private func session(_ script: String) throws -> [String] {
        let text = Self.wrapped(script)
        guard text.utf8.count < 200_000 else { throw ViyError(.badRequest, "This is too long for another Mac.", hint: "Give long lists of actions on standard input: --actions -") }
        return options + ["-o", "ControlMaster=no", "--", mac.host, text]
    }

    static func quoted(_ s: String) -> String { ShellWord.quoted(s) }

    /// The login shell over there may be any, and they quote differently. So it only sees letters and digits, and `sh` gets the script.
    static func wrapped(_ script: String) -> String {
        #"exec /bin/sh -c 'eval "$(echo "# + Data(script.utf8).base64EncodedString() + #" | /usr/bin/base64 -D)"'"#
    }

    /// Finds `viy`, says in a line whether it can be used, and becomes it. Before that line anything may come, from the files of the login shell.
    func script(_ words: [String]) -> String {
        let places = mac.viy.map { [$0.hasPrefix("~/") ? "\"$HOME\"/" + Self.quoted(String($0.dropFirst(2))) : Self.quoted($0)] }
            ?? ["\"$(command -v viy)\"", "/Applications/ViyVM.app/Contents/Helpers/viy", "\"$HOME\"/Applications/ViyVM.app/Contents/Helpers/viy", "/opt/homebrew/bin/viy", "/usr/local/bin/viy"]
        let version = viyVersion.split(separator: ".").prefix(2).joined(separator: ".")
        return """
        for v in \(places.joined(separator: " ")); do [ -x "$v" ] && break; v=; done
        [ "$v" ] || { echo 'viy-far missing'; exit 1; }
        n=$("$v" --version </dev/null 2>/dev/null)
        case "$n" in \(version)|\(version).*) ;; *) echo "viy-far version $n"; exit 1 ;; esac
        echo 'viy-far ok'
        unset VIY_MAC
        export VIY_FAR=1\(client.map { " VIY_CLIENT=" + Self.quoted($0) } ?? "")
        exec "$v" \(words.map(Self.quoted).joined(separator: " "))
        """
    }

    /// What the line of the script says: nil for good, otherwise why not.
    private func refusal(_ line: Substring) -> ViyError? {
        let words = line.split(separator: " ", maxSplits: 2).map(String.init)
        switch words.dropFirst().first {
        case "ok": return nil
        case "missing": return ViyError(.macUnavailable, "There is no viy on \(mac.name)" + (mac.viy.map { " at \($0)" } ?? "") + ".", hint: "Install ViyVM there, in Applications. If it is somewhere else, remove this Mac and add it with --viy <its path there>.")
        default: return ViyError(.macUnavailable, "ViyVM on \(mac.name) has the version \(words.count > 2 ? words[2] : "?"), and here it is \(viyVersion).", hint: "Install the same version on both.")
        }
    }

    // MARK: Running ssh

    struct Output: Sendable { var status: Int32; var out: Data; var errors: String }

    /// One run of `ssh`; ends it after `limit` seconds.
    private func ssh(_ arguments: [String], input: Data? = nil, limit: Double?) throws -> Output {
        let p = Process(), out = Pipe(), errors = Pipe(), stdin = Pipe()
        p.executableURL = URL(filePath: Self.program); p.arguments = arguments
        p.standardOutput = out; p.standardError = errors; p.standardInput = input == nil ? FileHandle.nullDevice : stdin
        try start(p)
        let texts = Mutex((Data(), Data())), reading = DispatchGroup(), box = Box(texts)
        for (file, first) in [(out.fileHandleForReading, true), (errors.fileHandleForReading, false)] {
            reading.enter()
            Thread.detachNewThread {
                while let part = try? file.read(upToCount: 64 << 10), !part.isEmpty { box.value.withLock { if first { $0.0 += part } else { $0.1 += part } } }
                reading.leave()
            }
        }
        if let input {
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            Thread.detachNewThread { try? stdin.fileHandleForWriting.write(contentsOf: input); try? stdin.fileHandleForWriting.close() }
        }
        let late = Flag()
        let timer = limit.map { limit in let w = DispatchWorkItem { late.raise(); p.terminate() }; DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: w); return w }
        p.waitUntilExit(); timer?.cancel()
        // Something that ssh started may hold its output open.
        _ = reading.wait(timeout: .now() + 2)
        let (o, e) = box.value.withLock { $0 }
        if late.isUp { throw ViyError(.macUnavailable, "\(mac.name) did not answer in \(Int(limit ?? 0)) seconds.", hint: "Try by hand: ssh \(mac.host) true") }
        return Output(status: p.terminationStatus, out: o, errors: String(decoding: e, as: UTF8.self))
    }
    private func start(_ p: Process) throws { do { try p.run() } catch { throw ViyError(.internalError, "Can't run \(Self.program): \(error.localizedDescription)") } }

    final class Box<T: Sendable>: Sendable { let value: Mutex<T>; init(_ v: consuming Mutex<T>) { value = v } }
    final class Flag: Sendable { private let up = Atomic(false); var isUp: Bool { up.load(ordering: .relaxed) }; func raise() { up.store(true, ordering: .relaxed) } }

    // MARK: The shared connection

    func isOpen() -> Bool { (try? ssh(options + ["-O", "check", "--", mac.host], limit: 5).status) == 0 }

    /// A failure counts for some seconds: one call of an agent asks several times, and each would wait for a Mac that sleeps.
    private static let failures = Mutex<[String: (time: ContinuousClock.Instant, error: ViyError)]>([:])

    /// Connects when there is no connection. Programs that come at the same time wait for the first one.
    public func open() throws {
        if isOpen() { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(folder.path, 0o700) == 0 else { throw ViyError(.internalError, "\(folder.path): \(String(cString: strerror(errno)))") }
        let gate = Darwin.open(folder.appending(path: tag + ".lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard gate >= 0, flock(gate, LOCK_EX) == 0 else { throw ViyError(.internalError, "Can't lock \(folder.path).") }
        defer { Darwin.close(gate) }
        if isOpen() { return }
        if let f = Self.failures.withLock({ $0[tag] }), f.time.duration(to: .now) < .seconds(5) { throw f.error }
        do {
            // Left by a connection that was killed; ssh would then go on alone.
            unlink(folder.appending(path: tag).path)
            // With a command, however short, it goes to the background by itself and keeps the time limit. With -N it would stay for ever.
            let r = try ssh(options + ["-o", "ControlMaster=yes", "-o", "ControlPersist=600", "-o", "ClearAllForwardings=yes", "--", mac.host, "true"], limit: Self.patience)
            guard r.status != 255 else { throw explained(r.errors) }
            guard isOpen() else { throw ViyError(.macUnavailable, "ssh to \(mac.name) works, but can't share its connection. \(Self.last(r.errors))") }
        } catch let e as ViyError {
            Self.failures.withLock { $0[tag] = (.now, e) }
            throw e
        }
    }

    /// Ends the shared connection.
    public func close() { _ = try? ssh(options + ["-O", "exit", "--", mac.host], limit: 5) }

    static func last(_ text: String) -> String { text.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? "" }

    /// What `ssh` said, with what a person can do about it.
    func explained(_ text: String) -> ViyError {
        func error(_ message: String, _ hint: String) -> ViyError { ViyError(.macUnavailable, message, hint: hint) }
        let said = Self.last(text), n = mac.name
        if text.contains("IDENTIFICATION HAS CHANGED") { return error("\(n) shows another key than before, so ssh does not trust it.", "Find out why before you change anything. See: ssh \(mac.host)") }
        if text.contains("Host key verification failed") { return error("ssh does not know \(n) yet.", "Connect once by hand, compare its key and accept it: ssh \(mac.host)") }
        if text.contains("Permission denied") || text.contains("Too many authentication failures") {
            return error("\(n) does not let you in without a password.", "Give it your key: ssh-copy-id \(mac.host). A key with a passphrase has to be in the agent: ssh-add --apple-use-keychain")
        }
        if text.contains("Could not resolve hostname") { return error("There is no Mac called \(mac.host) in this network. \(said)", "Check the name with: ssh \(mac.host)") }
        if text.contains("Connection refused") { return error("\(n) is there, but does not take ssh.", "Switch on Remote Login there: System Settings > General > Sharing") }
        if ["timed out", "No route to host", "Host is down", "Network is unreachable", "network is down"].contains(where: text.contains) {
            return error("\(n) is not reachable. \(said)", "It may be asleep, switched off, or in another network.")
        }
        return error("ssh to \(n) failed. \(said)", "Try by hand: ssh \(mac.host) true")
    }

    func lost() -> ViyError { ViyError(.macUnavailable, "The connection to \(mac.name) was lost.", hint: "What was asked last may be done or not: look before you ask again.") }

    // MARK: viy over there

    /// Its status and output, without what came before the line of the script.
    func viy(_ words: [String], input: Data? = nil, limit: Double? = 60) throws -> Output {
        try open()
        var r = try ssh(session(script(words)), input: input, limit: limit)
        let began = Self.beginning(r.out)
        try check(began?.line, r.status, r.errors)
        r.out = Data(r.out.dropFirst(began!.length))
        return r
    }

    private func check(_ line: Substring?, _ status: Int32, _ errors: String) throws {
        guard let line else {
            if status == 255 { throw isOpen() ? explained(errors) : lost() }
            throw ViyError(.macUnavailable, "viy did not start on \(mac.name). \(Self.last(errors))", hint: "Try by hand: ssh \(mac.host) true")
        }
        if let e = refusal(line) { throw e }
        // 255 is also what ssh says when it lost the other side.
        if status == 255, !isOpen() { throw lost() }
    }

    /// The line `viy-far …`, and how much of the output it and all before it take.
    static func beginning(_ data: Data) -> (line: Substring, length: Int)? {
        var start = data.startIndex
        while let end = data[start...].firstIndex(of: 10) {
            if data[start..<end].starts(with: Data("viy-far ".utf8)) { return (Substring(decoding: data[start..<end], as: UTF8.self), end + 1 - data.startIndex) }
            start = end + 1
        }
        return nil
    }

    /// The answer of a command with `--json`; its error becomes one here.
    public func answer<T: Decodable>(_ words: [String], input: Data? = nil, limit: Double? = 60) throws -> T {
        let r = try viy(words, input: input, limit: limit)
        if r.status != 0 { throw failure(r) }
        let d = JSONDecoder()
        do { return try d.decode(T.self, from: r.out) } catch { throw ViyError(.internalError, "viy on \(mac.name) gave an answer that can't be read.", hint: "Install the same version of ViyVM on both Macs.") }
    }
    /// The same for commands that have nothing to answer.
    public func run(_ words: [String], limit: Double? = 60) throws { let r = try viy(words, limit: limit); if r.status != 0 { throw failure(r) } }

    private func failure(_ r: Output) -> ViyError { Self.error(in: r.errors) ?? ViyError(.macUnavailable, "viy on \(mac.name) failed. \(Self.last(r.errors))") }

    /// What `viy … --json` writes when it fails; other lines may stand before it.
    public static func error(in text: String) -> ViyError? {
        struct Failed: Decodable { var error: ViyError }
        guard let start = text.hasPrefix("{") ? text.startIndex : text.range(of: "\n{").map({ text.index(after: $0.lowerBound) }) else { return nil }
        return (try? JSONDecoder().decode(Failed.self, from: Data(text[start...].utf8)))?.error
    }

    /// Runs `viy` over there as if it were here: its output goes to that of this process as it comes. Gives its exit code.
    public func stream(_ words: [String], stdin: Bool, to out: FileHandle = .standardOutput, errors: FileHandle = .standardError) throws -> Int32 {
        try open()
        let p = Process(), outPipe = Pipe(), errorPipe = Pipe()
        p.executableURL = URL(filePath: Self.program); p.arguments = try session(script(words))
        p.standardOutput = outPipe; p.standardError = errorPipe
        p.standardInput = stdin ? FileHandle.standardInput : FileHandle.nullDevice
        try start(p)
        // Ctrl-C ends both.
        let signals = [SIGINT, SIGTERM].map { n in
            signal(n, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: n, queue: .global())
            s.setEventHandler { p.terminate(); Foundation.exit(128 + n) }
            s.resume(); return s
        }
        defer { signals.forEach { $0.cancel() }; signal(SIGINT, SIG_DFL); signal(SIGTERM, SIG_DFL) }
        // Held back until viy has begun: without that it says why, and check() makes one error of it.
        let early = Box(Mutex<Data?>(Data())), reading = DispatchGroup()
        reading.enter()
        Thread.detachNewThread {
            while let part = try? errorPipe.fileHandleForReading.readSome(), !part.isEmpty { early.value.withLock { if $0 != nil { $0! += part } else { try? errors.write(contentsOf: part) } } }
            reading.leave()
        }
        let limit = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.patience, execute: limit)
        var before = Data(), line: Substring?
        while let part = try? outPipe.fileHandleForReading.readSome(), !part.isEmpty {
            if line != nil { try? out.write(contentsOf: part); continue }
            before += part
            guard let b = Self.beginning(before) else { continue }
            line = b.line; limit.cancel()
            early.value.withLock { if refusal(b.line) == nil { try? errors.write(contentsOf: $0 ?? Data()); $0 = nil } }
            if before.count > b.length { try? out.write(contentsOf: before.dropFirst(b.length)) }
        }
        p.waitUntilExit(); limit.cancel(); _ = reading.wait(timeout: .now() + 2)
        try check(line, p.terminationStatus, String(decoding: early.value.withLock { $0 } ?? Data(), as: UTF8.self))
        return p.terminationStatus
    }

    /// A command over there that speaks frames on its standard input and output. It ends when the socket is closed.
    func channel(_ words: [String]) throws -> FrameSocket {
        try open()
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { throw ViyError(.internalError, "No socket: \(String(cString: strerror(errno)))") }
        _ = fcntl(ends[0], F_SETFD, FD_CLOEXEC); _ = fcntl(ends[1], F_SETFD, FD_CLOEXEC)
        let p = Process(), theirs = FileHandle(fileDescriptor: ends[1], closeOnDealloc: true)
        p.executableURL = URL(filePath: Self.program); p.arguments = try session(script(words))
        p.standardInput = theirs; p.standardOutput = theirs; p.standardError = FileHandle.nullDevice
        do { try start(p) } catch { Darwin.close(ends[0]); throw error }
        try? theirs.close()
        // Byte by byte: what comes after the line belongs to the frames.
        var t = timeval(tv_sec: Int(Self.patience), tv_usec: 0), before = Data(), byte: UInt8 = 0
        setsockopt(ends[0], SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        while before.count < 64 << 10, read(ends[0], &byte, 1) == 1 {
            before.append(byte)
            guard byte == 10, let b = Self.beginning(before) else { continue }
            if let e = refusal(b.line) { Darwin.close(ends[0]); throw e }
            let s = FrameSocket(fd: ends[0]); s.setReceiveTimeout(seconds: 0)
            return s
        }
        Darwin.close(ends[0]); p.terminate()
        throw isOpen() ? ViyError(.macUnavailable, "viy did not start on \(mac.name).", hint: "Try by hand: ssh \(mac.host) true") : lost()
    }

    // MARK: Sockets of VMs

    /// Makes a socket over there usable here, and gives its path here. Doing it twice does no harm.
    func forward(_ remote: String) throws -> String {
        // ssh would put variables of this Mac into the path.
        guard remote.hasPrefix("/"), !remote.contains("$"), !remote.unicodeScalars.contains(where: { $0.value < 32 }) else { throw ViyError(.internalError, "\(mac.name) named a socket that can't be used.") }
        let here = folder.appending(path: "\(tag)-\(Self.hash([remote])).sock").path
        func plain(_ s: String) -> String { s.replacing("\\", with: "\\\\").replacing(":", with: "\\:").replacing("%", with: "%%") }
        let r = try ssh(options + ["-O", "forward", "-L", plain(here) + ":" + plain(remote), "--", mac.host], limit: 10)
        guard r.status == 0 else { throw isOpen() ? ViyError(.macUnavailable, "ssh did not forward the socket of the VM. \(Self.last(r.errors))", hint: "The sshd of \(mac.name) may forbid it: AllowStreamLocalForwarding") : lost() }
        return here
    }

    private static let known = Mutex<[String: String]>([:])
    /// Where the socket of a VM was the last time. The connection may be gone since then.
    func knownSocket(_ vm: String) -> String? { Self.known.withLock { $0["\(tag)/\(vm)"] } }

    /// Asks over there for the runner of a VM and forwards its socket.
    func socket(_ vm: String) throws -> String {
        let look = try look(vm)
        guard let remote = look.socket else { throw look.error ?? ViyError(.vmNotRunning, "\"\(vm)\" is not running on \(mac.name).", hint: "Run: viy start \(vm) --mac \(mac.name)") }
        let here = try forward(remote)
        Self.known.withLock { $0["\(tag)/\(vm)"] = here }
        return here
    }

    public func look(_ vm: String, note: Bool = false) throws -> MacLook { try answer(["macs", "look", vm] + (note ? ["--note"] : []) + ["--json"], limit: 30) }
    public func about() throws -> MacAbout { try answer(["macs", "about", "--json"], limit: 30) }
    /// With names as they are used here: `studio/test-1`.
    public func list() throws -> [VMSummary] {
        let all: [VMSummary] = try answer(["list", "--json"], limit: 15)
        return all.map { var s = $0; s.name = "\(mac.name)/\(s.name)"; return s }
    }
}

extension FileHandle {
    /// What is there now, at least a byte; empty at the end. `read(upToCount:)` waits until it has all.
    func readSome() throws -> Data {
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let n = Darwin.read(fileDescriptor, &buffer, buffer.count)
            if n >= 0 { return Data(buffer[0..<n]) }
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}
