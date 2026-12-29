import Foundation
import ViyCore
import ViyProtocol

/// `viy image ready`: how long its copies take beside a boot, that each begins in the same moment with nothing of the one before, and that it is
/// made anew when it is out of date. The screen of the Mac has to be unlocked. Repeat it: viy-e2e ready <image>, with VIY_ROUNDS=20 for more copies.
func readyChecks(_ home: Home, _ image: String) throws {
    let ready = LiveVM.name("ready", image), rounds = ProcessInfo.processInfo.environment["VIY_ROUNDS"].flatMap(Int.init) ?? 5
    func forget() throws { if home.names(.images).contains(ready) { try home.delete(.images, ready) } }
    func now() -> Double { Date().timeIntervalSince1970 }
    @discardableResult func viy(_ words: String...) throws -> (seconds: Double, output: String) {
        let p = Process(), out = Pipe(), began = now()
        p.executableURL = LiveVM.viy; p.arguments = words; p.standardOutput = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure("viy \(words.joined(separator: " ")) ended with \(p.terminationStatus)") }
        return (now() - began, text)
    }
    /// From the copy to the answer of the guest tools.
    func machine(_ from: String, _ name: String, _ body: (LiveVM, Double) throws -> Void) throws {
        let began = now()
        try withVM(LiveVM(home: home, image: from, name: LiveVM.name(name, image))) { vm in try vm.start(waitForGuest: true); try body(vm, now() - began) }
    }
    try forget()
    defer { try? forget() }

    var boot = 0.0
    try machine(image, "booted") { _, s in boot = s }
    let made = try viy("image", "ready", image, ready)
    print(String(format: "a boot %.1f s, making the ready image %.1f s", boot, made.seconds))
    let again = try viy("image", "ready", image, ready)
    guard again.seconds < 3, again.output.contains("up to date") else { throw Failure("it was made again though nothing had changed") }

    var times: [Double] = [], sessions: Set<String> = [], uuids: [String] = []
    for n in 1...rounds {
        try machine(ready, "quick") { vm, s in
            times.append(s)
            // Asked at once: two copies of one kernel might give the same numbers.
            uuids.append(try vm.sh("uuidgen").output)
            sessions.insert(try vm.sh("sysctl -n kern.bootsessionuuid").output)
            guard try vm.sh("test ! -e ~/left-behind && touch ~/left-behind").status == 0 else { throw Failure("a file of the copy before is there") }
            _ = try vm.until("clock", 5) { abs(now() - (Double(try vm.sh("date +%s").output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)) < 2.5 ? true : nil }
            _ = try vm.until("network", 10) { try vm.sh("curl -sS -m 8 -o /dev/null https://www.apple.com").status == 0 ? true : nil }
            let top: ExecResult = try vm.client.call("vm.exec", ExecRequest(command: Calm.look), timeout: 50).result.decode()
            vm.log(String(format: "copy %d after %.1f s, then %.0f%% idle", n, s, Calm.idle(top.output) ?? -1))
            guard n == 1 else { return }
            try withVM(LiveVM(home: home, image: ready, name: LiveVM.name("beside", image))) { other in
                do { try other.start() } catch let e as ViyError where e.code == .identityInUse { return other.log("beside the first one refused: \(e.message)") }
                throw Failure("two copies of one state ran together")
            }
        }
    }
    guard sessions.count == 1 else { throw Failure("some copies booted: \(sessions.count) boot sessions") }
    if Set(uuids).count < uuids.count { print("WARNING: copies gave the same random numbers; the guide has to say so") }
    times.sort()
    print(String(format: "%d copies: %.1f to %.1f s, half of them within %.1f s; a boot took %.1f s", times.count, times[0], times.last!, times[times.count / 2], boot))
    guard times[times.count / 2] < boot else { throw Failure("a boot is faster than going on from the saved desktop") }

    var b = try home.open(.images, ready)
    b.meta.ready!.key = "of another version"; try b.save()
    try viy("image", "ready", image, ready)
    guard try home.open(.images, ready).meta.ready!.key != "of another version", !home.names(.vms).contains("\(ready.prefix(57))-making") else { throw Failure("it was not made anew, or its VM is still there") }
}
