import Foundation
import ViyCore
import ViyProtocol

/// A VM on another Mac, used from here: commands, files, a film, the lost connection, and the machines of tests.
///
/// With VIY_MAC=<name of `viy macs`> that is a real one, and `image` is an image there. Without it this Mac plays both, with a stand-in for `ssh` and
/// a folder of its own for the VMs of the other; that needs a debug build. What it proves then: a runner that is started from outside of the session of
/// the user lives in it and outlives the command, and everything after `ssh` works. What it can't prove: `sshd`, its keys and its session.
///
/// The runner over there needs a permission of its own for an external disk, and macOS asks for it at the screen. When nobody can answer, give the
/// other Mac a folder on the startup disk with VIY_FAR_HOME; the image is copied into it.
func macsChecks(_ home: Home, _ image: String) throws {
    let far = try OtherMac(home, image), vm = LiveVM.name("macs", image), second = vm + "-2", files = FileManager.default
    defer { far.remove([vm, second]) }
    let began = Date()
    func log(_ text: String) { print("[\(vm) +\(String(format: "%5.1f", Date().timeIntervalSince(began)))] \(text)") }
    func check(_ what: String, _ good: Bool, _ why: @autoclosure () -> String = "") throws { guard good else { throw Failure("\(what): \(why())") }; log("\(what): ok") }
    let folder = files.temporaryDirectory.appending(path: "viy-macs-\(getpid())")
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }

    let shown = try far.viy("macs")
    try check("the other Mac is ready", shown.contains("ready"), shown)
    far.clean([vm, second])
    try far.viy("clone", image, vm, "--mac", far.name)
    try check("the copy is there and not here", far.viy("list", "--mac", far.name).contains(vm) && !home.names(.vms).contains(vm))
    try far.viy("start", vm, "--mac", far.name, "--wait")
    log("started")

    // The runner belongs to nobody of here now. The same as an agent and ViyTest do: requests over the forwarded socket.
    var c = try VMClient(mac: far.mac, vm: vm)
    func sh(_ line: String) throws -> String { let r: ExecResult = try c.call("vm.exec", ExecRequest(shell: line, timeout: 30), timeout: 60).result.decode(); return r.output }
    try check("a command", sh("launchctl managername") == "Aqua\n")
    guard let picture = try c.call("vm.screenshot", ScreenshotRequest()).data, picture.count > 20_000 else { throw Failure("no picture came") }
    log("a picture of \(picture.count) bytes")
    _ = try sh("open -a Terminal")
    try c.call("vm.input", ["actions": [InputAction.waitFor(.init(.window, app: "Terminal"), ms: 20_000), .waitFor(.init(.still), ms: 5_000), .type("touch ~/viy-typed\n")]], timeout: 90)
    try check("typing", sh("for i in 1 2 3 4 5 6 7 8 9 10; do [ -e ~/viy-typed ] && break; sleep 0.5; done; ls ~/viy-typed").hasSuffix("viy-typed\n"))
    try check("output and exit code of viy exec", far.run(["exec", vm, "--mac", far.name, "--", "/bin/sh", "-c", "echo 'a b'; exit 3"]) == (3, "a b\n"))

    var bytes = Data(count: 16 << 20); bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
    let up = folder.appending(path: "a file.bin"), back = folder.appending(path: "back.bin"), film = folder.appending(path: "film.mov")
    try bytes.write(to: up)
    let copying = Date()
    try far.viy("copy", up.path, "\(vm):~/viy copy.bin", "--mac", far.name); try far.viy("copy", "\(vm):~/viy copy.bin", back.path, "--mac", far.name)
    try check("16 MiB there and back in \(String(format: "%.1f", Date().timeIntervalSince(copying))) s", Data(contentsOf: back) == bytes)

    try c.call("vm.record_start", RecordingRequest(path: film.path))
    _ = try sh("open -a TextEdit; sleep 3")
    let r: RecordingInfo = try c.call("vm.record_stop", timeout: 120).result.decode()
    try check("the film is here", r.path == film.path && (files.attributesOfItem(atPath: film.path)[.size] as? Int ?? 0) > 10_000, "\(r)")

    // The connection goes away, the VM does not notice. What the stand-in forwards is only a link to the socket, and nothing can cut that.
    far.cut()
    if far.isReal {
        do { _ = try sh("true"); throw Failure("a command came through a closed connection") } catch let e as ViyError { try check("the loss is told", e.code == .macUnavailable, "\(e)") }
    }
    c = try VMClient(mac: far.mac, vm: vm)
    try check("a new connection finds the same VM", sh("ls ~/viy-typed").hasSuffix("viy-typed\n"))

    try far.viy("stop", vm, "--mac", far.name)
    try check("the journal over there", far.viy("journal", vm, "--mac", far.name).contains("viy-typed"))
    try far.viy("delete", vm, "--mac", far.name)

    // Machines of tests: they end with the tests, also when those can't say goodbye.
    var desk: FarDesk? = try FarDesk(far.mac)
    guard try desk!.ask(.lock) == .bool(true) else { throw Failure("other tests hold the lock over there") }
    try desk!.ask(.clone(image: image, name: second, base: image)); try desk!.ask(.start(name: second, network: false))
    log("the machine of a test started")
    far.cut(); desk = nil
    let end = Date().addingTimeInterval(60)
    while try SSHLink(far.mac).look(second).state.isOff == false { guard Date() < end else { throw Failure("the machine still runs a minute after its tests are gone") }; usleep(500_000) }
    log("it switched itself off")
    let said: [String] = try FarDesk(far.mac).ask(.sweep).decode()
    try check("the next tests clean up", said.contains { $0.contains(second) }, "\(said)")
}

/// Another Mac, or this one in its part.
final class OtherMac {
    let mac: Mac, isReal: Bool
    var name: String { mac.name }
    private(set) var environment = ProcessInfo.processInfo.environment
    private let drop: () -> Void, end: () -> Void

    init(_ home: Home, _ image: String) throws {
        if let mac = try Mac.fromEnvironment() {
            self.mac = mac; isReal = true; drop = { SSHLink(mac).close() }; end = {}
            // The words of the scenario say where.
            environment["VIY_MAC"] = nil
            return
        }
        #if DEBUG
        let files = FileManager.default, source = try home.open(.images, image).url
        // On the disk of the image, so that its copy takes no space.
        let place = (ProcessInfo.processInfo.environment["VIY_FAR_HOME"].map { URL(filePath: $0) } ?? source.deletingLastPathComponent().deletingLastPathComponent().appending(path: "run")).appending(path: "test-macs-\(getpid())")
        let near = files.temporaryDirectory.appending(path: "viy-near-\(getpid())")
        let far = try StandIn(home: place, environment: ["VIY_SESSION": "none"]), mac = far.mac(viy: LiveVM.viy)
        self.mac = mac; isReal = false; drop = { far.cut() }
        end = { far.remove(); far.forget(mac); for f in [place, near] { try? files.removeItem(at: f) } }
        try files.createDirectory(at: far.home.folder(.images), withIntermediateDirectories: true); try files.createDirectory(at: near, withIntermediateDirectories: true)
        let there = far.home.folder(.images).appending(path: image)
        if Home.sameDisk(source, place) { try files.copyItem(at: source, to: there) } else {
            // To another disk FileManager writes out the holes too, 128 GB in place of 16.
            let all = try files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil), meter = CopyMeter(all, nil)
            try files.createDirectory(at: there, withIntermediateDirectories: true)
            for f in all { try meter.copy(f, to: there.appending(path: f.lastPathComponent)) }
        }
        try Mac.add(mac, support: near)
        environment.merge(["VIY_SSH": StandIn.program.path, "VIY_SUPPORT": near.path, "VIY_HOME": near.path, "VIY_TEST_CREDENTIALS": near.appending(path: "accounts.json").path]) { $1 }
        #else
        throw Failure("name another Mac in VIY_MAC, or use a debug build, where this Mac can play it")
        #endif
    }

    func cut() { drop() }

    func run(_ words: [String]) throws -> (Int32, String) {
        let p = Process(), out = Pipe()
        p.executableURL = LiveVM.viy; p.arguments = words; p.environment = environment; p.standardOutput = out; p.standardInput = FileHandle.nullDevice
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, text)
    }
    /// Fails when the command does; what it says about that is on the screen already.
    @discardableResult
    func viy(_ words: String...) throws -> String {
        let (status, text) = try run(words)
        guard status == 0 else { throw Failure("viy \(words.joined(separator: " ")) ended with \(status)") }
        return text
    }

    /// Only machines of this scenario.
    func clean(_ names: [String]) {
        let link = SSHLink(mac)
        for n in names where n.hasPrefix("test-") {
            guard let state = try? link.look(n).state else { continue }
            if !state.isOff { try? link.run(["stop", n, "--force", "--json"]) }
            try? link.run(["delete", n, "--json"])
        }
    }
    func remove(_ names: [String]) {
        if ProcessInfo.processInfo.environment["VIY_KEEP"] == "1" { return }
        clean(names); end()
    }
}
