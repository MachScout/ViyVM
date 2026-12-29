import Foundation
import Security
import ViyProtocol

/// The session of the user who is logged in at the screen. Only there are the window server and the login Keychain that the runner of a VM needs.
/// What `ssh` starts lives outside of it, and so does what it starts.
///
/// `launchctl asuser` would need root. But every user may give launchd a job for `gui/<their own number>`, also from outside. Tried on macOS 27.4 from
/// a background session: the job runs in the session Aqua, and a process that it starts in a session of its own (`setsid`) goes on when the job is over
/// and taken away. That `sshd` makes no difference to that is an assumption.
public enum LoginSession {
    /// Whether this process is in a session with a screen. VIY_SESSION is `here` for what `run` started, so that it does not start itself again.
    public static var isHere: Bool {
        let known = ProcessInfo.processInfo.environment["VIY_SESSION"]
        if known == "here" { return true }
        #if DEBUG
        // To try `run` from inside of the session.
        if known == "none" { return false }
        #endif
        var id = SecuritySessionId(), a = SessionAttributeBits()
        return SessionGetInfo(callerSecuritySession, &id, &a) == errSecSuccess && a.contains(.sessionHasGraphicAccess)
    }

    private static var domain: String { "gui/\(getuid())" }
    /// Whether this user is logged in at the screen.
    public static var exists: Bool { launchctl(["print", domain]) == 0 }

    private static func launchctl(_ words: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(filePath: "/bin/launchctl"); p.arguments = words
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// Files between the two sides. Not beside the VMs: from a disk that ignores owners, as external ones do, launchd takes no job.
    struct Desk {
        var url = FileManager.default.temporaryDirectory.appending(path: "viy-session-\(UUID().uuidString)")
        var job: URL { url.appending(path: "job.plist") }
        var words: URL { url.appending(path: "words.json") }
        var out: URL { url.appending(path: "out") }
        var errors: URL { url.appending(path: "errors") }
        var began: URL { url.appending(path: "began.json") }
        /// Why the command was not even started.
        var trouble: URL { url.appending(path: "trouble.json") }
        var status: URL { url.appending(path: "status") }
    }

    /// The job for launchd. Without `Interactive` it would get less of the processor and the disk than an application, and a VM with it.
    static func job(_ label: String, _ executable: URL, _ folder: URL, environment: [String: String]) -> [String: Any] {
        ["Label": label, "ProgramArguments": [executable.path, "macs", "in-session", folder.path], "RunAtLoad": true, "AbandonProcessGroup": true, "ProcessType": "Interactive",
         "EnvironmentVariables": environment.filter { $0.key.hasPrefix("VIY_") }.merging(["VIY_SESSION": "here"]) { $1 }, "StandardOutPath": folder.appending(path: "job.log").path, "StandardErrorPath": folder.appending(path: "job.log").path]
    }

    /// Runs `viy` with these words in the session of the user, and waits for its end. Without the user it says so at once.
    public static func run(_ words: [String], executable: URL, limit: Double = 660) throws -> (status: Int32, out: Data, errors: Data) {
        let label = "com.machscout.viyvm.session.\(UUID().uuidString)", files = FileManager.default, desk = Desk()
        try files.createDirectory(at: desk.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: desk.url) }
        try JSONEncoder().encode(words).write(to: desk.words)
        try PropertyListSerialization.data(fromPropertyList: job(label, executable, desk.url, environment: ProcessInfo.processInfo.environment), format: .xml, options: 0).write(to: desk.job)
        guard launchctl(["bootstrap", domain, desk.job.path]) == 0 else {
            if exists { throw ViyError(.macUnavailable, "macOS did not start viy in the session of \(NSUserName()).", hint: "Start the VM once at that Mac: viy start") }
            throw ViyError(.macUnavailable, "\(NSUserName()) is not logged in at the screen of this Mac, and a VM needs that.", hint: "Log in there once. A Mac without a person can do it by itself: System Settings > Users & Groups > Automatically log in as")
        }
        defer { _ = launchctl(["bootout", "\(domain)/\(label)"]) }
        return try answer(desk, limit: limit)
    }

    static func answer(_ desk: Desk, limit: Double) throws -> (status: Int32, out: Data, errors: Data) {
        let start = Date()
        var mark: ProcessMark?
        while true {
            if mark == nil { mark = (try? Data(contentsOf: desk.began)).flatMap { try? JSONDecoder().decode(ProcessMark.self, from: $0) } }
            // Asked before the files: they are the last thing it writes.
            let gone = mark.map { !$0.isAlive } ?? (Date().timeIntervalSince(start) > 20)
            if FileManager.default.fileExists(atPath: desk.status.path) { break }
            if let e = (try? Data(contentsOf: desk.trouble)).flatMap({ try? JSONDecoder().decode(ViyError.self, from: $0) }) { throw e }
            if gone || Date().timeIntervalSince(start) > limit { throw ViyError(.internalError, "viy did not end as it should in the session of \(NSUserName()).") }
            usleep(50_000)
        }
        let status = try Int32(String(contentsOf: desk.status, encoding: .utf8)) ?? 1
        return (status, (try? Data(contentsOf: desk.out)) ?? Data(), (try? Data(contentsOf: desk.errors)) ?? Data())
    }

    /// The side in the session of the user: does what is written in the folder. A disk that sleeps needs some seconds; what takes longer is macOS that asks.
    public static func serve(_ folder: URL, executable: URL, home: Home = .current(), patience: Double = 15) throws {
        let desk = Desk(url: folder), files = FileManager.default, p = Process()
        try JSONEncoder().encode(ProcessMark.current).write(to: desk.began, options: .atomic)
        do { try home.checkAccess(after: patience) { throw $0 } } catch let e as ViyError { return try JSONEncoder().encode(e).write(to: desk.trouble, options: .atomic) }
        p.executableURL = executable; p.arguments = try JSONDecoder().decode([String].self, from: Data(contentsOf: desk.words))
        for f in [desk.out, desk.errors] { files.createFile(atPath: f.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        p.standardOutput = try FileHandle(forWritingTo: desk.out); p.standardError = try FileHandle(forWritingTo: desk.errors); p.standardInput = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        try Data("\(p.terminationStatus)".utf8).write(to: desk.status, options: .atomic)
    }
}
