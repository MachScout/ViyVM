import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

struct Exec: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run a command in the VM as the user at its screen, or as root.",
        discussion: """
        Prints what the command printed and ends with its exit code; 124 means the time ran out.
          viy exec vm -- /usr/bin/open -a TextEdit      viy exec vm --shell 'ls ~/Desktop | wc -l'
        In the background it prints an id at once. With the id it shows the output so far, and ends with 3 while the command runs.
          viy exec vm --background --shell 'make test'  viy exec vm --id c1-k7mq [--stop]
          viy wait vm --command c1-k7mq [--text Listening]
        """)
    @Argument var vm: String
    @Argument(help: "Program with its full path, and its arguments, after --.") var command: [String] = []
    @Option(help: "A line for zsh instead of a program.") var shell: String?
    @Option(help: "Seconds, 30 without it, up to 600; in the background no limit without it.") var timeout: Double?
    @Flag(help: "Run it as root, outside of the user's session.") var root = false
    @Flag(help: "Print an id and don't wait for the end.") var background = false
    @Option(help: "A command in the background: show its state and its output so far.") var id: String?
    @Flag(help: "With --id: end it and everything it started.") var stop = false
    @OptionGroup var common: Common

    func request() throws -> ExecRequest {
        if id != nil {
            guard command.isEmpty, shell == nil, timeout == nil, !background, !root else { throw ViyError(.badRequest, "With --id only --stop is given.") }
            return ExecRequest(id: id, stop: stop ? true : nil)
        }
        guard !stop else { throw ViyError(.badRequest, "--stop needs the --id of a command in the background.") }
        guard command.isEmpty != (shell == nil) else { throw ViyError(.badRequest, "Give either a program after -- or --shell.") }
        return ExecRequest(command: command.isEmpty ? nil : command, shell: shell, timeout: timeout, background: background ? true : nil, root: root ? true : nil)
    }

    func run() throws {
        let request = try request(), client = try VMClient(home: common.home, vm: vm), timeout = timeout ?? 30
        func tell(_ s: String) { FileHandle.standardError.write(Data("viy: \(s)\n".utf8)) }
        if request.id != nil || request.background == true {
            let s: CommandState = try client.call(request.method, request, timeout: 30).result.decode()
            if common.json { return Output.json(s) }
            if request.id == nil { return print(s.id) }
            FileHandle.standardOutput.write(Data(s.output.utf8)); FileHandle.standardError.write(Data(s.errors.utf8))
            tell(s.line)
            if let q = s.asked { tell("macOS asks on the screen of the VM: \(q) The command waits for the answer.\n\(s.hint ?? "")") } else if let hint = s.hint { tell(hint) }
            if stop { return }
            if s.timedOut == true { throw ExitCode(124) }
            if s.status != 0 { throw ExitCode(s.status ?? 3) }
            return
        }
        let r: ExecResult = try client.call(request.method, request, timeout: min(600, max(1, timeout)) + 15).result.decode()
        if common.json { Output.json(r) } else {
            FileHandle.standardOutput.write(Data(r.output.utf8)); FileHandle.standardError.write(Data(r.errors.utf8))
            if r.truncated { FileHandle.standardError.write(Data("viy: the output was longer than 1 MiB and was cut\n".utf8)) }
            if let q = r.asked { tell("macOS asks on the screen of the VM: \(q) The command was ended.\n\(r.hint ?? "")") } else {
                if r.timedOut { tell("ended after \(Int(timeout)) s") }
                if let hint = r.hint { tell(hint) }
            }
        }
        if r.timedOut { throw ExitCode(124) }
        if r.status != 0 { throw ExitCode(r.status) }
    }
}

struct Copy: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Copy a file or a folder to the VM or from it.",
        discussion: """
        The path in the VM is written as <vm>:<path>; ~ there is the home folder of its user.
          viy copy build/My.app vm:/Applications/       viy copy vm:~/Desktop/a.txt .
        """)
    @Argument var from: String
    @Argument var to: String
    @Flag(help: "Replace what is already there.") var replace = false
    @OptionGroup var common: Common

    /// `vm:path`; a colon after a slash belongs to a file name.
    static func remote(_ s: String) -> (vm: String, path: String)? {
        guard let i = s.firstIndex(of: ":"), i != s.startIndex, !s[..<i].contains("/") else { return nil }
        return (String(s[..<i]), String(s[s.index(after: i)...]))
    }
    static func local(_ s: String) -> String {
        let path = URL(fileURLWithPath: (s as NSString).expandingTildeInPath).path
        return s.hasSuffix("/") && !path.hasSuffix("/") ? path + "/" : path
    }

    func run() throws {
        let request: CopyRequest, vm: String
        switch (Self.remote(from), Self.remote(to)) {
        case (nil, let r?): request = CopyRequest(direction: .toVM, hostPath: Self.local(from), vmPath: r.path, replace: replace); vm = r.vm
        case (let r?, nil): request = CopyRequest(direction: .fromVM, hostPath: Self.local(to), vmPath: r.path, replace: replace); vm = r.vm
        default: throw ViyError(.badRequest, "One of the two paths has to be in a VM.", hint: "Write it as <vm>:<path>.")
        }
        let sum: Transfer.Sum = try common.client(vm).call("vm.copy", request, timeout: 6 * 3600).result.decode()
        if common.json { return Output.json(sum) }
        print("\(sum.path): \(sum.bytes) bytes")
    }
}

struct Wait: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Wait until something is so in the VM.",
        discussion: """
        Ends with 0 when it is, and with 3 when the time ran out.
          viy wait vm --window TextEdit --title Notes      viy wait vm --text "Welcome" --timeout 30
          viy wait vm --element Save --role Button         viy wait vm --app Safari --gone
          viy wait vm --still                              viy wait vm --window TextEdit --still
          viy wait vm --connection api.example.com         viy wait vm --lookup '*.example.com'
          viy wait vm --command c1-k7mq                    viy wait vm --command c1-k7mq --text Listening
          viy wait vm --any --conditions '[{"kind":"window","app":"Safari"},{"kind":"text","text":"Error"}]'
        """)
    @Argument var vm: String
    @Option(help: "Window of this application.") var window: String?
    @Option(help: "Window with this in its title; needs Accessibility.") var title: String?
    @Option(help: "Element with this in its name; needs Accessibility.") var element: String?
    @Option(help: "Role of the element, for example Button.") var role: String?
    @Option(help: "Element with this in its value.") var value: String?
    @Option(help: "Element with this identifier, all of it; with --window or --title the identifier of the window.") var id: String?
    @Option(help: "Element in the row of a table or list with this text. Alone: the row itself.") var row: String?
    @Option(help: "Command in the background, from viy exec --background: it has ended, or with --text its output has had this.") var command: String?
    @Option(help: "Text on the screen, or with --command in its output.") var text: String?
    @Option(help: "Running application.") var app: String?
    @Flag(help: "The screen has stopped changing.") var still = false
    @Option(help: "Event of this type, for example window.opened.") var event: String?
    @Option(help: "Connection to this server, or something sent to it; needs --net at the start.") var connection: String?
    @Option(help: "Question to DNS about this name; needs --net at the start.") var lookup: String?
    @Option(help: "Cursor of the network log: what came after it counts too.") var netSince: String?
    @Flag(help: "Wait until it is not there.") var gone = false
    @Option(help: "JSON list of conditions instead of the options above.") var conditions: String?
    @Flag(help: "One of the conditions is enough.") var any = false
    @Option(help: "Seconds, up to 60, with a command 600.") var timeout = 10.0
    @Option(help: "Cursor: events after it count too.") var since: String?
    @OptionGroup var common: Common

    func list() throws -> [WaitCondition] {
        if let conditions {
            guard [window, title, element, role, value, id, row, command, text, app, event, connection, lookup].allSatisfy({ $0 == nil }), !gone, !still else { throw ViyError(.badRequest, "Use either --conditions or the other options.") }
            do { return try JSONDecoder().decode([WaitCondition].self, from: Data(conditions.utf8)) } catch { throw ViyError(.badRequest, "Bad conditions: \(error)") }
        }
        let g = gone ? true : nil
        var all: [WaitCondition] = []
        if let event {
            guard let type = EventType(rawValue: event) else { throw ViyError(.badRequest, "Unknown event type \"\(event)\".", hint: EventType.allCases.map(\.rawValue).joined(separator: ", ")) }
            // Beside an event, the application and the title say whose event.
            return [WaitCondition(.event, gone: g, app: app ?? window, title: title, event: type)]
        }
        if window != nil || title != nil { all.append(.init(.window, gone: g, app: window, title: title, id: element == nil && role == nil && value == nil && row == nil ? id : nil)) }
        if element != nil || role != nil || value != nil || row != nil || id != nil && all.isEmpty { all.append(.init(.element, gone: g, role: role, name: element, value: value, id: id, row: row)) }
        if let command { all.append(.init(.command, gone: g, id: command, text: text)) } else if let text { all.append(.init(.text, gone: g, text: text)) }
        if let connection { all.append(.init(.connection, host: connection)) }
        if let lookup { all.append(.init(.lookup, host: lookup)) }
        if let app { all.append(.init(.app, gone: g, app: app)) }
        if still { all.append(.init(.still)) }
        guard !all.isEmpty else { throw ViyError(.badRequest, "Say what to wait for.", hint: "See: viy wait --help") }
        return all
    }

    func run() throws {
        let r: WaitResult = try VMClient(home: common.home, vm: vm)
            .call("vm.wait_for", WaitRequest(conditions: list(), mode: any ? .any : nil, timeout: timeout, since: since, networkSince: netSince), timeout: timeout + 30).result.decode()
        if common.json { Output.json(r) } else {
            print(String(format: r.satisfied ? "yes, after %.1f s" : "no, waited %.1f s", r.seconds))
            for c in r.found.compactMap(\.command) { print(c.line) }
        }
        if !r.satisfied { throw ExitCode(3) }
    }
}

struct Tools: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Guest tools of a VM.", subcommands: [Update.self])
    struct Update: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Replace the guest tools of a running VM; the Accessibility permission stays.")
        @Argument var vm: String
        @Option(help: "ViyGuestTools.app to install; the one that came with viy without it.") var package: String?
        @OptionGroup var common: Common
        func run() throws {
            let app = package.map { URL(fileURLWithPath: $0) } ?? Programs.guestTools
            guard FileManager.default.fileExists(atPath: app.path) else {
                throw ViyError(.badRequest, "There is no package of guest tools.", hint: "Build it with scripts/build.sh, or name it with --package.")
            }
            let s: VMStatus = try VMClient(home: common.home, vm: vm).call("vm.update_tools", ["path": app.path], timeout: 240).result.decode()
            if common.json { return Output.json(s) }
            print("Updated: " + s.guest.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.version)" }.joined(separator: ", "))
        }
    }
}
