import Foundation
import ViyCore
import ViyProtocol

extension Home {
    /// Runs `viy image build …`, or `viy create …` for a VM, as its own session, so that it outlives this process. Comes back when the build goes on,
    /// or with the reason why it did not begin.
    public func startBuild(_ name: String, _ arguments: [String], machine: Bool = false, program: URL = Programs.viy, timeout: Double = 30) throws {
        try Self.check(name: name)
        let log = FileManager.default.temporaryDirectory.appending(path: "viy-build-\(name).log")
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        setOwnSession(&attributes)
        var environment = ProcessInfo.processInfo.environment; environment.merge(self.environment) { $1 }
        let words = ([program.path] + (machine ? ["create"] : ["image", "build"]) + [name] + arguments + ["--json"]).map { strdup($0) } + [nil], env = environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { (words + env).forEach { free($0) } }
        var pid = pid_t()
        let failed = posix_spawn(&pid, program.path, &actions, &attributes, words, env)
        guard failed == 0 else { throw ViyError(.internalError, "Can't start the build: \(String(cString: strerror(failed))).") }
        let end = Date().addingTimeInterval(timeout), folder = buildsFolder.appending(path: name)
        while Date() < end {
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) == pid {
                struct Answer: Decodable { var error: ViyError }
                let said = (try? Data(contentsOf: log)) ?? Data()
                throw (try? JSONDecoder().decode(Answer.self, from: said))?.error ?? ViyError(.internalError, "The build ended at once: \(String(decoding: said.prefix(400), as: UTF8.self))")
            }
            if BuildRecord.read(folder)?.pid == pid {
                // Nobody else waits for it, and a zombie would stay until this program ends.
                Thread.detachNewThread { [pid] in var s: Int32 = 0; waitpid(pid, &s, 0) }
                return
            }
            usleep(50_000)
        }
        throw ViyError(.timeout, "The build did not begin in \(Int(timeout)) seconds.", hint: "See: viy image list")
    }

    /// Interrupts a build. It can go on later from its last finished stage.
    public func stopBuild(_ name: String) throws {
        let folder = buildsFolder.appending(path: name)
        guard VMLock.isHeld(folder), let pid = BuildRecord.read(folder)?.pid else { throw ViyError(.vmNotRunning, "\"\(name)\" is not being built now.") }
        kill(pid, SIGTERM)
        for _ in 0..<100 { if !VMLock.isHeld(folder) { return }; usleep(50_000) }
        throw ViyError(.timeout, "The build of \"\(name)\" does not stop.")
    }

    public func discardBuild(_ name: String, store: any CredentialStore = Credentials.store()) throws { try Builder(existing: name, home: self, store: store).discard() }
}
