import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// Pausing and going on: what is refused meanwhile, the clock, the links and the picture afterwards, and how a paused VM is saved and stopped.
@Sendable func pauseChecks(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("paused", image))) { vm in
        /// `viy` as a person calls it, so that its words are checked too.
        func state() -> VMState { home.state(vm.name).state }
        func late() throws -> Double { Date().timeIntervalSince1970 - (Double(try vm.sh("date +%s").output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) }
        func round(_ seconds: UInt32) throws {
            try home.pause(vm.name)
            guard state() == .paused else { throw Failure("state after a pause: \(state())") }
            let s = try vm.status()
            guard s.state == .paused, s.frozen == nil else { throw Failure("a paused VM says \(s.state.rawValue), frozen \(s.frozen ?? 0)") }
            for (what, body) in [("a command", { _ = try vm.sh("true") }), ("input", { try vm.input(.key("escape")) }), ("a wait", { _ = try vm.client.call("vm.wait_for", WaitRequest(conditions: [WaitCondition(.still)])) })] as [(String, () throws -> Void)] {
                guard vm.code(body) == .vmPaused else { throw Failure("\(what) was not refused") }
            }
            _ = try vm.screenshot()
            sleep(seconds)
            let began = Date()
            try home.pause(vm.name, false)
            let took = Date().timeIntervalSince(began), l = try late()
            vm.log(String(format: "after %d s of pause: went on in %.1f s, the clock is %.0f s late", seconds, took, l))
            guard state() == .guestReady, abs(l) < 2.5 else { throw Failure("state \(state()), clock \(l) s late") }
        }
        try vm.start(waitForGuest: true)
        let boot = try vm.sh("sysctl -n kern.bootsessionuuid").output, began = Date()
        // Works on over the pause, so it ends later by its length.
        let c: CommandState = try vm.client.call("vm.exec_start", ExecRequest(shell: "sleep 6; echo done", background: true)).result.decode()
        try round(8)
        // Longer than the link of the guest tools lasts without a word.
        try round(22)
        let r = try vm.client.call("vm.wait_for", WaitRequest(conditions: [WaitCondition(.command, id: c.id)], timeout: 20), timeout: 40).result.decode() as WaitResult
        guard r.satisfied, Date().timeIntervalSince(began) > 30 else { throw Failure("the command in the background: \(r)") }
        // macOS 13.6 put the clock back some seconds after a short pause.
        for _ in 0..<12 { let l = try late(); guard abs(l) < 2.5 else { throw Failure("the clock was right and is \(Int(l)) s late now") }; usleep(500_000) }
        guard try vm.sh("sysctl -n kern.bootsessionuuid").output == boot, try vm.status().frozen == nil else { throw Failure("not the same system, or its picture stands still") }
        let log = try String(contentsOf: home.url.appending(path: "vms/\(vm.name)/run.log"), encoding: .utf8)
        guard !log.contains("guest link lost"), !log.contains("has stood still") else { throw Failure("the log tells of a lost link or a frozen picture") }

        try home.pause(vm.name)
        try home.stop(vm.name, save: true)
        guard state() == .saved else { throw Failure("state after saving a paused VM: \(state())") }
        try vm.start(waitForGuest: true)
        guard try vm.sh("sysctl -n kern.bootsessionuuid").output == boot, try abs(late()) < 2.5 else { throw Failure("the saved VM did not go on") }
        vm.log("saved out of a pause, and went on")
        try home.pause(vm.name)
        try home.stop(vm.name)
        guard state() == .stopped else { throw Failure("state after a shutdown: \(state())") }
        try vm.start()
        try home.pause(vm.name)
        try home.stop(vm.name, force: true)
        guard state() == .stopped else { throw Failure("state after switching off: \(state())") }
        vm.log("a paused VM was shut down and switched off")
    }
}

/// macOS Recovery comes, says what it is, and the start after it is a usual one.
@Sendable func recoveryChecks(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("recovery", image))) { vm in
        try home.start(vm.name, executable: LiveVM.viy, recovery: true, waitForGuest: true)
        try vm.connect()
        let s = try vm.status()
        guard s.state == .running, s.recovery == true else { throw Failure("state \(s.state.rawValue), recovery \(s.recovery ?? false)") }
        vm.log("Recovery shows: \(try vm.texts().map(\.text).joined(separator: " | ").prefix(300)); picture in \(vm.keepPicture())")
        guard vm.code({ _ = try vm.sh("true") }) == .guestNotConnected else { throw Failure("a command was not refused") }
        do { try home.stop(vm.name, save: true); throw Failure("Recovery was saved") } catch let e as ViyError where e.code == .badRequest {}
        let began = Date()
        try home.stop(vm.name); vm.disconnect()
        vm.log(String(format: "shut down in %.1f s", Date().timeIntervalSince(began)))
        try vm.start(waitForGuest: true)
        guard try vm.status().recovery == nil else { throw Failure("the usual start is Recovery too") }
        try home.stop(vm.name, save: true)
        do { try home.start(vm.name, executable: LiveVM.viy, recovery: true); throw Failure("Recovery started beside a saved state") } catch let e as ViyError where e.code == .badRequest { vm.log("refused: \(e.message)") }
        guard home.open(vm.name)?.savedAt != nil else { throw Failure("a refused start lost the state") }
    }
}

extension Home { fileprivate func open(_ vm: String) -> VMBundle? { try? open(.vms, vm) } }
