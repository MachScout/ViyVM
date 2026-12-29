import Foundation
import ViyProtocol

/// Checks `vm.exec` and says what to ask the guest for.
enum CommandMethods {
    /// Seconds in the background; without a limit there is none.
    static let longest = 86_400.0

    /// The guest's method, its parameters, and how long its answer may take.
    static func plan(_ r: ExecRequest, _ hello: Hello?) throws -> (String, JSONValue, Double) {
        func bad(_ why: String) -> ViyError { ViyError(.badRequest, why) }
        if let id = r.id {
            guard r.command == nil, r.shell == nil, r.timeout == nil, r.background == nil, r.root == nil else { throw bad("With id only stop is given.") }
            try needBackground(hello)
            // Ending may take a few seconds, when something does not listen.
            return ("exec.look", try JSONValue(encoding: CommandRequest(id: id, stop: r.stop)), 15)
        }
        guard r.stop == nil else { throw bad("stop needs the id of a command in the background.") }
        guard (r.command == nil) != (r.shell == nil) else { throw bad("Give either command or shell.") }
        // Older tools would run it as the user and say nothing.
        if r.root == true { try need(.asRoot, "commands as root", hello) }
        if r.background == true {
            guard (1...longest).contains(r.timeout ?? 1) else { throw bad("timeout of a command in the background must be 1 to \(Int(longest)) seconds.") }
            try needBackground(hello)
            return ("exec.start", try JSONValue(encoding: r), 10)
        }
        // The guest gets a little longer than the command may take.
        return ("exec.run", try JSONValue(encoding: r), min(600, max(1, r.timeout ?? 30)) + 8)
    }

    static func needBackground(_ hello: Hello?) throws { try need(.background, "commands in the background", hello) }

    private static func need(_ c: Capability, _ what: String, _ hello: Hello?) throws {
        guard let hello else { throw GuestConnection.gone }
        guard !hello.capabilities.contains(c) else { return }
        throw ViyError(.toolsOutdated, "The guest tools of this VM (\(hello.version)) don't know \(what).", hint: "Update them: viy tools update <vm>")
    }
}
