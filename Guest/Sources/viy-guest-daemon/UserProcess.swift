import Foundation
import ViyGuestCore
import ViyProtocol

/// Runs commands for the user at the screen, inside their session, so that `open` and session services work.
/// Started by the daemon and not by ViyGuestTools.app: children of the app would share its Accessibility permission.
enum UserProcess {
    static func run(_ command: [String], timeout: Double, key: String? = nil) throws -> ExecResult { try asRoot(asUser(command), timeout: timeout, key: key) }

    private static func asUser(_ command: [String]) throws -> [String] {
        try check(command)
        guard let s = ConsoleSession.current() else { throw ViyError(.guestNotConnected, "Nobody is logged in.", hint: "Log in first, for example by typing the password of the account macos on the login screen.") }
        // asuser enters the session, sudo becomes the user with a fresh environment.
        return ["/bin/launchctl", "asuser", String(s.uid), "/usr/bin/sudo", "-H", "-u", s.user, "--"] + command
    }

    private static func check(_ command: [String]) throws {
        guard let program = command.first, program.hasPrefix("/") else { throw ViyError(.badRequest, "Give the full path of the program, or use shell.") }
    }

    private static let background = BackgroundCommands()

    static func run(_ r: ExecRequest) throws -> ExecResult { try asRoot(words(r), timeout: min(600, max(1, r.timeout ?? 30)), key: r.key) }
    static func start(_ r: ExecRequest) throws -> CommandState { try background.start(words(r), timeout: r.timeout.map { max(1, $0) }) }
    static func look(_ r: CommandRequest) throws -> CommandState { try background.look(r) }
    static func waits(_ id: String) throws -> Bool { try background.waits(id) }

    /// The whole command line for a request.
    private static func words(_ r: ExecRequest) throws -> [String] {
        let command: [String]
        switch (r.command, r.shell) {
        case (let c?, nil): command = c
        case (nil, let line?): command = CommandRunner.shell(line)
        default: throw ViyError(.badRequest, "Give either command or shell.")
        }
        guard r.root == true else { return try asUser(command) }
        try check(command)
        // sudo gives the environment of root, as it gives that of the user above.
        return ["/usr/bin/sudo", "-H", "-u", "root", "--"] + command
    }

    static func asRoot(_ command: [String], timeout: Double, key: String? = nil) throws -> ExecResult { try CommandRunner.run(command, timeout: timeout, key: key) }
}
