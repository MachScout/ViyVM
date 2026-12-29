import ApplicationServices
import Foundation
import ViyGuestCore
import ViyProtocol

// Runs as root from launchd: shutdown, settings, commands. It never reads the interface.
signal(SIGPIPE, SIG_IGN)

if CommandLine.arguments.contains("--ax-status") {
    // For checking that commands started by the daemon do not have the Accessibility permission of ViyGuestTools.app.
    print("accessibility \(AXIsProcessTrusted()) uid \(getuid())")
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--transfer"), i + 1 < CommandLine.arguments.count { Files.child(CommandLine.arguments[i + 1]) }
if let i = CommandLine.arguments.firstIndex(of: Conditions.word) { Conditions.child(CommandLine.arguments.dropFirst(i + 1).first) }
guard getuid() == 0 else { log("viy-guest-daemon must run as root"); exit(1) }

let door = LinkDoor(.root), desk = SessionDesk()
desk.start()
HostLink(
    hello: {
        let os = ProcessInfo.processInfo.systemVersion
        return Hello(role: .root, version: guestToolsVersion, os: os.version, build: os.build, user: "root", capabilities: [.power, .session, .exec, .files, .tools, .ports, .growDisk, .background, .asRoot, .dialed, .sharedAccess] + Part.all.flatMap(\.can))
    },
    handlers: Part.handlers(with: [
        "session.get": { _ in
            let s = try ConsoleSession.read()
            return try JSONValue(encoding: ScreenUser(user: s?.user, locked: s?.locked))
        },
        // Only for the login screen: with a user logged in ViyGuestTools.app knows more.
        "focus.get": { _ in
            let s = SecureInput.current(), owner = s.pid.map { SecureInput.owner($0) }
            return try JSONValue(encoding: FocusInfo(accessibility: false, loginScreen: !s.loggedIn, app: owner, secureOwner: owner, token: "root-\(s.pid ?? 0)-\(s.loggedIn)"))
        },
        "power.shutdown": { _ in
            // Answered first: the link goes down with the system.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                Settings.beforeTheEnd()
                let r = try? UserProcess.asRoot(["/sbin/shutdown", "-h", "now"], timeout: 20)
                log("shutdown: \(r.map { "\($0.status) \($0.output)" } ?? "failed")")
            }
            return .object([:])
        },
        // After a pause the guest's clock is late by its length, and macOS 13 does not notice.
        "clock.set": { p in
            let now = (try p.decode() as ClockRequest).time
            guard now > 1_600_000_000, now < 10_000_000_000 else { throw ViyError(.badRequest, "clock.set needs the time in seconds.") }
            // To where it would be: a clock that was set on purpose stays as far from the right time as it was.
            let late = try Conditions.desk.putRight(now, always: true)
            return try JSONValue(encoding: ClockAnswer(late: late))
        },
        // macOS remembers answers of DNS, and would neither ask again nor notice a new rule. Only root can make it forget.
        "net.forget_names": { _ in
            _ = try UserProcess.asRoot(["/usr/bin/killall", "-HUP", "mDNSResponder"], timeout: 5)
            return .object([:])
        },
        "net.owners": { try JSONValue(encoding: PortOwners.find(($0.decode() as PortOwnersRequest).ports) { (try? UserProcess.asRoot(PortOwners.nettopArguments, timeout: 2))?.output ?? "" }) },
        "disk.grow": { _ in try JSONValue(encoding: DiskGrow.run()) },
        "settings.apply": { _ in try JSONValue(encoding: Settings.apply()) },
        "files.transfer": { try Files.transfer($0.decode()) },
        "tools.update": { try ToolsUpdate.run($0.decode()) },
        "exec.run": { try JSONValue(encoding: UserProcess.run($0.decode(ExecRequest.self))) },
        "exec.start": { try JSONValue(encoding: UserProcess.start($0.decode())) },
        // The runner has seen that macOS asks for something and nobody answers. Also for a copy, by its token.
        "exec.end_waiting": { try .bool(CommandRunner.endWaiting(($0.decode() as CommandRequest).id)) },
        // The same for one in the background, which is left alone.
        "exec.waits": { try .bool(UserProcess.waits(($0.decode() as CommandRequest).id)) },
        "exec.look": { try JSONValue(encoding: UserProcess.look($0.decode())) },
    ]),
    inbox: door.inbox()
).start()
Conditions.watchClock()
dispatchMain()
