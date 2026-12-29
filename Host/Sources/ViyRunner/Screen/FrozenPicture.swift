import AppKit
import ViyCore
import ViyProtocol

/// Writes down what may tell why the picture of the screen stands still: where the processes wait that make it, on this Mac and in the
/// VM, and what this Mac has logged about them.
@MainActor final class FrozenPicture {
    let folder: URL
    init(_ vm: VMBundle) throws { folder = try FrozenPictures.folder(for: vm) }

    /// A line for `about.txt`, with the time as in `run.log`.
    func note(_ line: String) {
        let url = folder.appending(path: "about.txt"), data = Data("\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) \(line)\n".utf8)
        guard let file = try? FileHandle(forWritingTo: url) else { try? data.write(to: url); return }
        defer { try? file.close() }
        _ = try? file.seekToEnd(); try? file.write(contentsOf: data)
    }

    func add(_ name: String, _ data: Data) { do { try data.write(to: folder.appending(path: name)) } catch { note("\(name) was not written: \(error.localizedDescription)") } }

    /// $1 is the folder; then come the processes: the runner, the VM, and those that draw. The first two are looked at first, because
    /// the picture may come back at any moment. The kernel says nothing about graphics as long as all is well.
    private static let script = #"""
    cd $1 && shift || exit 1
    /usr/bin/log show --last 1m --info --debug --timezone UTC --style compact --predicate "processID IN {${(j:, :)@}} OR subsystem BEGINSWITH 'pid/$2/' OR
      processID == 0 AND senderImagePath MATCHES '.*(GPU|AGX|IOSurface).*'" > mac.log 2>&1 &
    { /usr/bin/uptime; /usr/sbin/sysctl vm.swapusage kern.memorystatus_vm_pressure_level; /bin/ps -o pid,stat,pcpu,time,etime,rss -p ${(j:,:)@} } > processes.txt 2>&1
    names=(runner vm)
    for n in {1..$#}; do print $argv[n] ${names[n]:-graphics-$argv[n]}; done |
      /usr/bin/xargs -P 6 -L 1 /bin/sh -c '/usr/bin/sample $0 1 -file $1.txt > $1.failed 2>&1 && rm $1.failed'
    wait
    """#

    /// Takes one to ten seconds, by the number of programs in the VM; once it was 44, while this Mac was busy with its disk.
    func lookHere(runner: Int32 = getpid()) async {
        let found = await Task.detached { VMProcesses(runner: runner) }.value
        if found == nil { note("the processes of the VM were not found") }
        let all = [runner] + (found.map { [$0.machine] + $0.graphics } ?? []), p = Process()
        p.executableURL = URL(filePath: "/bin/zsh"); p.arguments = ["-fc", Self.script, "zsh", folder.path] + all.map(String.init)
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                p.terminationHandler = { _ in c.resume() }
                do { try p.run() } catch { p.terminationHandler = nil; c.resume(throwing: error) }
            }
            note("the stacks of \(all.count) processes on this Mac are there")
        } catch { note("the stacks on this Mac were not taken: \(error.localizedDescription)") }
    }

    /// Took 8 to 58 seconds, by what else there was to do.
    func lookThere(_ guest: GuestHub) async {
        do {
            let (method, params, timeout) = try CommandMethods.plan(ExecRequest(shell: GuestStacks.script, timeout: 180, root: true), guest.parts[.root]?.hello)
            let r: ExecResult = try await guest.call(.root, method, params, timeout: timeout).decode()
            add("guest.txt", Data((r.output + r.errors).utf8))
            note("the stacks in the VM are there")
        } catch { note("the stacks in the VM were not taken: \((error as? ViyError)?.message ?? "\(error)")") }
    }
}
