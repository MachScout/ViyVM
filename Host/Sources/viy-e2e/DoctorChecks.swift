import Foundation
import ViyCore
import ViyProtocol

/// What `viy doctor` can only tell with real VMs: that macOS shows a running one, that Accessibility of the guest tools is written down,
/// and what a runner that was killed leaves behind. Assumed until this has passed: the process of a VM is called
/// com.apple.Virtualization.VirtualMachine on every macOS from 15 on, and it ends together with its runner.
func doctorChecks(_ home: Home, _ image: String) throws {
    /// The answer of the command itself, so that signature, Keychain and signals are the real ones.
    func ask(_ vm: LiveVM) throws -> [Finding] {
        let p = Process(), out = Pipe(), began = Date()
        p.executableURL = LiveVM.viy; p.arguments = ["doctor", "--json"]; p.standardOutput = out
        p.environment = ProcessInfo.processInfo.environment.merging(home.environment) { $1 }
        try p.run()
        let c = try JSONDecoder().decode(Checkup.self, from: out.fileHandleForReading.readDataToEndOfFile())
        p.waitUntilExit()
        guard p.terminationStatus == (c.ready ? 0 : 1) else { throw Failure("it ended with \(p.terminationStatus), ready is \(c.ready)") }
        vm.log(String(format: "viy doctor: %.1f s, ", Date().timeIntervalSince(began)) + c.findings.filter { $0.state != .fine }.map { "\($0.name) \($0.state)" }.joined(separator: ", "))
        return c.findings
    }
    func one(_ f: [Finding], _ name: String) throws -> Finding { guard let x = f.first(where: { $0.name == name }) else { throw Failure("nothing about \(name)") }; return x }

    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("doctor", image), prepare: { $0.meta.accessibility = nil })) { vm in
        guard try !one(ask(vm), "places").text.contains(vm.name) else { throw Failure("it runs before its start") }
        try vm.start(waitForGuest: true)
        let running = try ask(vm), places = try one(running, "places")
        guard places.text.contains(vm.name) else { throw Failure("places: \(places.text)") }
        guard !running.contains(where: { $0.name == "leftovers" && $0.text.contains(vm.name) }) else { throw Failure("a VM that runs is told as a leftover") }
        guard try one(running, "app").state == .fine else { throw Failure("app: \(try one(running, "app").text)") }

        let told = try vm.status().accessibility
        guard told != nil, try home.open(.vms, vm.name).meta.accessibility == told else { throw Failure("Accessibility \(told.map(String.init) ?? "?") was not written down") }

        guard let runner = RunRecord.read(try home.bundleURL(.vms, vm.name))?.pid, kill(runner, SIGKILL) == 0 else { throw Failure("no runner to kill") }
        _ = try vm.until("the end of the runner", 10) { VMLock.isHeld(try home.bundleURL(.vms, vm.name)) ? nil : true }
        guard try ask(vm).contains(where: { $0.name == "leftovers" && $0.state == .advice && $0.text.contains(vm.name) }) else { throw Failure("the killed runner was not told") }
    }
}
