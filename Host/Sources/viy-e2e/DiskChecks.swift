import Foundation
import ViyCore
import ViyProtocol

/// The disk with a running VM is taken away by force: once it is back at once, as after a bad cable, and once it stays away. The VM has to end by
/// itself, say why, and leave its files free. Its own disk is empty, so nothing of the image is used but its hardware model.
@Sendable func lostDiskChecks(_ home: Home, _ image: String) throws {
    let files = FileManager.default, folder = URL(filePath: "/tmp/viy-lost-\(getpid())"), mount = folder.appending(path: "disk"), dmg = folder.appending(path: "disk.sparseimage")
    let name = LiveVM.name("lost", image), from = try home.open(.images, image)
    func hdiutil(_ a: String...) throws { _ = try MacReadings.output("/usr/bin/hdiutil", a, limit: 60) }
    func connect() throws { try hdiutil("attach", "-quiet", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, dmg.path) }
    try files.createDirectory(at: mount, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    try hdiutil("create", "-quiet", "-type", "SPARSE", "-size", "20g", "-fs", "APFS", "-volname", "viy-lost", dmg.path)
    try connect()
    defer { try? hdiutil("detach", "-quiet", "-force", mount.path) }

    let there = Home(url: mount.appending(path: "home")), vm = there.url.appending(path: "vms/\(name)")
    try files.createDirectory(at: vm, withIntermediateDirectories: true)
    for f in ["config.json", "nvram.bin", "viy.json"] { try files.copyItem(at: from.url.appending(path: f), to: vm.appending(path: f)) }
    guard files.createFile(atPath: vm.appending(path: "disk.img").path, contents: nil), truncate(vm.appending(path: "disk.img").path, 8 << 30) == 0 else { throw Failure("no disk for the VM") }
    // Not that of the image: other checks may run on copies of it.
    var bundle = try there.open(.vms, name)
    bundle.config.machineIdentifier = MachineIdentity.identifier(ecid: MachineIdentity.randomECID()); try bundle.save()
    // One that goes on in spite of all can't be reached through its folder any more.
    var last: Int32 = 0, signal: Int32 = 0
    defer { if last > 0, lives(last) { kill(last, SIGTERM) } }

    /// A runner is a child of this process and stays in the list after its end until somebody asks for it.
    func lives(_ pid: Int32) -> Bool {
        var status: Int32 = 0
        guard waitpid(pid, &status, WNOHANG) == pid else { return kill(pid, 0) == 0 }
        signal = status & 0x7f; return false
    }
    func pid() throws -> Int32 {
        guard let r = RunRecord.read(vm), r.state == .running, kill(r.pid, 0) == 0 else { throw Failure("no runner: \(String(describing: RunRecord.read(vm)))") }
        last = r.pid; return last
    }
    func wait(_ what: String, _ seconds: Double, _ done: () -> Bool) throws {
        let began = Date()
        while !done() { guard Date().timeIntervalSince(began) < seconds else { throw Failure("\(what): not in \(seconds) s") }; usleep(50_000) }
        print(String(format: "%@ after %.1f s", what, Date().timeIntervalSince(began)))
    }
    /// The process of the VM itself, which macOS starts for the runner, has to go too, or it holds one of the two places.
    func machine(of runner: Int32) throws -> Int32 { guard let p = VMProcesses(runner: runner) else { throw Failure("the process of the VM was not found") }; return p.machine }

    for back in [true, false] {
        try there.start(name, executable: LiveVM.viy)
        let runner = try pid(), machine = try machine(of: runner)
        // With a journal that is open: what it can't write any more must not end the process.
        _ = try? VMClient(home: there, vm: name, clientId: "viy-e2e").call("vm.screenshot")
        guard try files.contentsOfDirectory(atPath: there.journalFolder.path).contains(where: { $0.contains(name) }) else { throw Failure("the runner keeps no journal") }
        print("started, \(back ? "the disk comes back at once" : "the disk stays away")")
        try hdiutil("detach", "-quiet", "-force", mount.path)
        if back {
            try connect()
            try wait("the runner has ended", 20) { !lives(runner) }
            try wait("the VM has ended", 5) { !lives(machine) }
        } else {
            try wait("the VM has ended", 15) { !lives(machine) }
            // It waits for the disk for half a minute, to write down what happened.
            try wait("the runner has ended", 45) { !lives(runner) }
            try connect()
        }
        guard signal == 0 else { throw Failure("the runner crashed: signal \(signal)") }
        guard !lives(machine) else { throw Failure("the VM runs on without its runner") }
        let s = there.state(name)
        guard s.state == .failed, !VMLock.isHeld(vm) else { throw Failure("afterwards: \(s)") }
        if back { guard s.error?.message.contains("went away") == true else { throw Failure("the reason is not told: \(String(describing: s.error))") } }
        print("then: \(s.error?.message ?? "no reason")")
    }
    // It starts again, and a disk that stays changes nothing.
    try there.start(name, executable: LiveVM.viy)
    let runner = try pid(); sleep(2)
    guard lives(runner) else { throw Failure("it ended by itself") }
    try there.stop(name, force: true)
    guard there.state(name).state == .stopped else { throw Failure("after a stop: \(there.state(name))") }
    try there.deleteVM(name)
}
