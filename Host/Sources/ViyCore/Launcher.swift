import Foundation
import ViyProtocol

/// The user that a freshly installed macOS 27 creates at its first start: a JSON file, or the JSON itself, which then
/// reaches the runner through a pipe and never lies on the disk.
public enum FirstBoot: Sendable { case file(URL), account(user: String, password: Secret, fullName: String) }

extension Home {
    /// Starts `viy run <name>` as its own session, so it outlives this process, and waits until the VM runs.
    /// A saved VM goes on from where it was; with `fresh` it forgets that and boots.
    /// `network` starts it with network control; a VM that was saved with it always has it.
    /// `shares` are folders for this run only: neither in the settings of the VM nor in the list of those that VMs may have.
    /// `waitForGuest` waits further, until the guest tools of the user's session answer.
    /// `recovery` starts macOS Recovery instead of macOS. It has no guest tools, so there `waitForGuest` waits for its screen.
    public func start(_ name: String, executable: URL, readOnlyDisks: [URL] = [], firstBoot: FirstBoot? = nil, showWindow: Bool = false, fresh: Bool = false, network: Bool = false, shares: [SharedFolder] = [], recovery: Bool = false, waitForGuest: Bool = false, timeout: Double = 30) throws {
        let vm = try open(.vms, name)
        if VMLock.isHeld(vm.url) { throw ViyError(.vmInUse, "\"\(name)\" is already running.", hint: state(name).state == .paused ? "It is paused. Let it go on: viy resume \(name)" : "See: viy list") }
        try? FileManager.default.removeItem(at: RunRecord.url(vm.url))

        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, vm.log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        setOwnSession(&attributes)
        var environment = ProcessInfo.processInfo.environment
        environment.merge(self.environment) { $1 }
        var words = [executable.path, "run", name]
        for disk in readOnlyDisks { words += ["--disk", disk.path] }
        var pipe: [Int32] = [-1, -1]
        defer { pipe.forEach { if $0 >= 0 { close($0) } } }
        switch firstBoot {
        case nil: break
        case .file(let file): words += ["--first-boot-account", file.path]
        case .account(let user, let password, let fullName):
            let json = try JSONEncoder().encode(["user": user, "password": password.reveal(), "fullName": fullName])
            // Smaller than what a pipe holds, so writing does not wait for the reader.
            guard json.count < 4096, Darwin.pipe(&pipe) == 0, json.withUnsafeBytes({ write(pipe[1], $0.baseAddress, $0.count) }) == json.count else { throw ViyError(.internalError, "Can't hand over the account.") }
            close(pipe[1]); pipe[1] = -1
            posix_spawn_file_actions_adddup2(&actions, pipe[0], 3)
            words += ["--first-boot-account", "/dev/fd/3"]
        }
        if showWindow { words.append("--window") }
        if fresh { words.append("--fresh") }
        if network { words.append("--net") }
        // As one word: a name may begin with a dash.
        for s in shares { words.append("--share=" + s.word) }
        if recovery { words.append("--recovery") }
        let arguments = words.map { strdup($0) } + [nil], env = environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { (arguments + env).forEach { free($0) } }
        var pid = pid_t()
        let failed = posix_spawn(&pid, executable.path, &actions, &attributes, arguments, env)
        guard failed == 0 else { throw ViyError(.internalError, "Can't start the runner: \(String(cString: strerror(failed))).") }

        // macOS 27 took two minutes from a slow external disk.
        let limit = waitForGuest ? max(timeout, 240) : timeout, end = Date().addingTimeInterval(limit)
        while Date() < end {
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) == pid {
                let s = state(name)
                throw s.error ?? ViyError(.vmFailed, "The runner of \"\(name)\" ended at once.", hint: "See \(vm.log.path)")
            }
            let r = RunRecord.read(vm.url), now = r?.state
            if now == .guestReady || now == .running && (!waitForGuest || recovery && r?.recoveryShown == true) { return }
            usleep(50_000)
        }
        if RunRecord.read(vm.url)?.state == .running {
            if recovery { throw ViyError(.timeout, "\"\(name)\" runs, but macOS Recovery showed no text on its screen in \(Int(limit)) seconds.", hint: "See the screen with: viy screenshot") }
            throw ViyError(.guestNotConnected, "\"\(name)\" runs, but its guest tools did not answer in \(Int(limit)) seconds.", hint: vm.meta.hasTools ? "See the screen with: viy screenshot \(name)" : Self.unknownTools(name))
        }
        throw ViyError(.timeout, "\"\(name)\" did not start in \(Int(timeout)) seconds.", hint: "See \(vm.log.path)")
    }

    /// Holds a running VM where it is, in the memory of this Mac, or lets it go on. `person` as in `stop`.
    /// Input that came before is done first, so this may take a while. A VM that is there already is no error.
    public func pause(_ name: String, _ on: Bool = true, person: Bool = false, client: String = "cli-\(getpid())") throws {
        try VMClient(home: self, vm: name, clientId: client).call(on ? "vm.pause" : "vm.resume", .object(["person": .bool(person)]), timeout: Self.pausePatience)
    }
    public static let pausePatience = 120.0

    /// How to go on with a VM in which guest tools have never answered.
    public static func unknownTools(_ name: String) -> String {
        "Guest tools have never answered in it. If it has none: viy start \(name) --fresh --window --disk \(ShellWord.told(Programs.guestToolsDisk.path)), and in its Terminal: sudo \"/Volumes/ViyVM Guest Tools/install.sh\""
    }

    /// Asks the runner to stop and waits until the VM's files are free.
    /// `person` is true when a person asks in ViyVM.app; anybody else is refused while a person controls the VM.
    /// With `save` the VM is not shut down: its memory goes into a file, and the next start goes on from there.
    public func stop(_ name: String, force: Bool = false, save: Bool = false, person: Bool = false, client: String = "cli-\(getpid())", timeout: Double = 60) throws {
        let vm = try open(.vms, name)
        let client = try VMClient(home: self, vm: name, clientId: client)
        do { try client.call("vm.stop", .object(["force": .bool(force), "save": .bool(save), "person": .bool(person)]), timeout: save ? 600 : timeout) }
        catch let e as ViyError where e.code == .vmFailed { /* The runner may leave before its answer; the lock decides. */ }
        for _ in 0..<100 { if !VMLock.isHeld(vm.url) { return }; usleep(50_000) }
        throw ViyError(.timeout, "\"\(name)\" is still running.", hint: "Run: viy stop \(name) --force")
    }
}

/// A session of its own, and signals as a program from the terminal has them: worker threads block SIGTERM, and a child
/// would keep that and could not be asked to end.
public func setOwnSession(_ attributes: inout posix_spawnattr_t?) {
    var none = sigset_t(), all = sigset_t()
    sigemptyset(&none); sigfillset(&all)
    posix_spawnattr_setsigmask(&attributes, &none)
    posix_spawnattr_setsigdefault(&attributes, &all)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
}
