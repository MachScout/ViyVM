import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

/// `--mac studio` and VIY_MAC: the same command, done by the `viy` of another Mac. Only commands with files of this Mac run here, and reach
/// the VM over its forwarded socket.
enum FarCommands {
    /// Whole commands that go there as they are. What is not here is refused, so that a new command does not quietly work on the wrong Mac.
    static let there: Set = ["list", "clone", "move", "set", "start", "pause", "resume", "stop", "save", "delete", "state", "ip", "changes", "input", "elements", "act", "grant", "type-credential", "events", "wait",
                             "exec", "net", "tools", "show", "hide", "update", "system", "conditions", "doctor", "journal", "usage"]
    /// These are always about this Mac, also when VIY_MAC is set: the library of the tests in Python asks for the other Mac with
    /// `viy test-machine far`.
    static let here: Set = ["macs", "mcp", "run", "test-machine"]
    /// These need the window server or the Keychain.
    static func needsSession(_ command: any ParsableCommand) -> Bool { command is Start || command is MacsCommand.Accounts }
    /// These change nothing, so they end when the other Mac is gone. All others finish what they began.
    static let looking: Set = ["list", "state", "ip", "changes", "elements", "events", "wait", "net", "journal", "usage"]

    static func common(_ command: any ParsableCommand) -> Common? {
        Mirror(reflecting: command).children.lazy.compactMap { ($0.value as? OptionGroup<Common>)?.wrappedValue }.first
    }

    static func mac(_ common: Common) throws -> Mac? {
        if let name = common.mac { return try Mac.named(name) }
        return try Mac.fromEnvironment()
    }

    /// The words without `--mac` and its value.
    static func words(_ all: [String]) -> [String] {
        var out: [String] = [], rest = all[...]
        while let w = rest.popFirst() {
            if w == "--" { return out + [w] + rest }
            if w == "--mac" { _ = rest.popFirst() } else if !w.hasPrefix("--mac=") { out.append(w) }
        }
        return out
    }

    /// The exit code when the command was done somewhere else; nil when it is to run in this process.
    static func run(_ command: any ParsableCommand, _ all: [String]) throws -> Int32? {
        let verb = all.first ?? "", environment = ProcessInfo.processInfo.environment
        if environment["VIY_FAR"] != nil { beFar(verb) }
        if needsSession(command), environment["VIY_FAR"] ?? environment["SSH_CONNECTION"] != nil, !LoginSession.isHere, common(command)?.mac == nil {
            let r = try LoginSession.run(all, executable: Programs.viy)
            FileHandle.standardOutput.write(r.out); FileHandle.standardError.write(r.errors)
            return r.status
        }
        // They run here and find the other Macs themselves.
        if command is TestCommand || command is TestMachineCommand.Clean { return nil }
        guard let common = common(command), common.mac != nil || !here.contains(verb), let mac = try mac(common) else { return nil }
        try check(command, verb, mac)
        if hasFiles(command) { return nil }
        // Only this one reads its standard input; of all others it belongs to the script around them.
        return try SSHLink(mac).stream(words(all), stdin: (command as? Input)?.actions == "-")
    }

    static func hasFiles(_ command: any ParsableCommand) -> Bool {
        command is Copy || command is DebugCommand.Run || command is DebugCommand.Wait || command is Screenshot || command is Record.Begin || command is Record.End || command is Net.Capture.Begin || command is Net.Capture.End
    }

    static func check(_ command: any ParsableCommand, _ verb: String, _ mac: Mac) throws {
        func no(_ why: String, _ hint: String? = nil) -> ViyError { ViyError(.badRequest, why, hint: hint) }
        switch command {
        case let c as Start:
            guard c.firstBootAccount == nil else { throw no("A password does not go to another Mac.", "Start it with --first-boot-account on \(mac.name) itself.") }
            guard c.disks.allSatisfy({ $0.hasPrefix("/") }) else { throw no("--disk needs the whole path of a file on \(mac.name).") }
            // From ~ it is the home folder over there.
            for s in try c.share.map(SharedFolder.parse) where !s.path.hasPrefix("/") && !s.path.hasPrefix("~") { throw no("--share needs the whole path of a folder on \(mac.name), not \"\(s.path)\".") }
        case let c as Tools.Update where c.package != nil: throw no("--package is a file of this Mac.", "Without it \(mac.name) takes the guest tools of its own ViyVM.")
        default:
            guard there.contains(verb) || hasFiles(command) else {
                let what = common(command)?.mac == nil ? "VIY_MAC is set to \(mac.name), and viy \(verb) works only on the Mac where it is called." : "viy \(verb) works only on the Mac where it is called."
                throw no(what, "Images, accounts and settings stay on their Mac: run it there" + (common(command)?.mac == nil ? ", or unset VIY_MAC." : "."))
            }
        }
    }

    /// Called from another Mac.
    private static func beFar(_ verb: String) {
        guard looking.contains(verb) else { return }
        Thread.detachNewThread {
            // macOS tells of the end of a reader only to those who also ask for something.
            var p = pollfd(fd: STDOUT_FILENO, events: Int16(POLLPRI), revents: 0)
            while poll(&p, 1, -1) < 0, errno == EINTR {}
            if p.revents & Int16(POLLHUP | POLLERR) != 0 { Foundation.exit(141) }
        }
    }
}
