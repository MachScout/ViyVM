import ArgumentParser
import Foundation
import ViyCore
import ViyProtocol

struct DebugCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "debug", abstract: "Build an Xcode project on this Mac and run it in a VM.",
        discussion: """
        The VM needs nothing from Xcode. How a run ended is told with its output, and a crash with file and line: see docs/guide/xcode.md. There are no breakpoints.
          viy debug run vm ~/Projects/My --scheme My -- --reset
          viy debug run vm ~/Projects/My --scheme My --background      prints an id
          viy debug wait vm c1-k7mq --timeout 300
        """, subcommands: [Run.self, Wait.self])

    struct Run: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Build a scheme, copy its product into the VM and run it there.",
            discussion: """
            Prints what the program printed and ends with its exit code; after a signal that is 128 and its number, which a program may also give by itself, and 124 when --timeout ended it. \
            What still runs in the VM from the last run of the same product of this project is ended first. Ctrl-C ends the build, and later only the waiting.
            """)
        @Argument var vm: String
        @Argument(help: "A .xcodeproj, a .xcworkspace, or the folder with it.") var project: String
        @Argument(help: "Arguments for the program, after --.") var arguments: [String] = []
        @Option(help: "Name of the scheme.") var scheme: String
        @Option(help: "Configuration to build.") var configuration = "Debug"
        @Option(help: ArgumentHelp("A variable for the program; may be repeated.", valueName: "name=value")) var env: [String] = []
        @Option(help: "End the program after so many seconds; no limit without it.") var timeout: Double?
        @Flag(help: "Print an id and don't wait for the end.") var background = false
        @OptionGroup var common: Common

        func environment() throws -> [String: String] {
            try env.reduce(into: [:]) { all, text in
                guard let cut = text.unicodeScalars.firstIndex(of: "=") else { throw ViyError(.badRequest, "\"\(text)\" is no variable.", hint: "Like: --env LANG=uk_UA.UTF-8") }
                all[String(text.unicodeScalars[..<cut])] = String(text.unicodeScalars[text.unicodeScalars.index(after: cut)...])
            }
        }

        func found() throws -> XcodeProject { try XcodeProject(Copy.local(project), scheme: scheme, configuration: configuration) }

        func run() throws {
            let project = try found(), environment = try environment(), vm = try DebugCommand.whole(vm, common), client = try common.client(self.vm), stop = TestStop()
            let call: DebugRun.Call = { try client.call($0, $1, timeout: $2).result }
            func tell(_ s: String) { FileHandle.standardError.write(Data("viy: \(s)\n".utf8)) }
            signal(SIGINT, SIG_IGN)
            let ctrlC = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
            ctrlC.setEventHandler { stop.stop() }; ctrlC.activate()
            let run = try DebugRun.start(project, vm: vm, arguments: arguments, environment: environment, limit: timeout, stop: stop, say: tell, call)
            ctrlC.cancel(); signal(SIGINT, SIG_DFL)
            if background { return common.json ? Output.json(run) : print(run.id) }
            tell("\(run.id) runs \(run.place)")
            var told: String?
            while true {
                // A question of macOS on the screen of the VM holds the program up, and nobody would know why.
                let s = try run.wait(20, call)
                if !s.command.running { return try DebugCommand.show(s, common.json) }
                if let hint = s.command.hint, hint != told { s.lines.forEach(tell); told = hint }
            }
        }
    }

    struct Wait: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Wait for the end of a run and tell how it ended; ends with 3 while the program still runs.",
                                                        discussion: "To end it: viy exec <vm> --id <id> --stop")
        @Argument var vm: String
        @Argument(help: "From viy debug run --background.") var id: String
        @Option(help: "Seconds.") var timeout = 60.0
        @OptionGroup var common: Common

        func run() throws {
            let client = try common.client(vm)
            try DebugCommand.show(DebugRun.find(id, vm: DebugCommand.whole(vm, common)).wait(timeout) { try client.call($0, $1, timeout: $2).result }, common.json)
        }
    }

    /// As agents name it: `studio/demo` on another Mac.
    static func whole(_ vm: String, _ common: Common) throws -> String { try FarCommands.mac(common).map { "\($0.name)/\(vm)" } ?? vm }

    static func show(_ s: DebugRun.State, _ json: Bool) throws {
        if json { Output.json(s) } else {
            FileHandle.standardOutput.write(Data(s.command.output.utf8)); FileHandle.standardError.write(Data(s.command.errors.utf8))
            FileHandle.standardError.write(Data(s.lines.map { "viy: \($0)\n" }.joined().utf8))
        }
        if s.command.running { throw ExitCode(3) }
        if s.command.timedOut == true { throw ExitCode(124) }
        if let c = s.command.status, c != 0 { throw ExitCode(c) }
    }
}
