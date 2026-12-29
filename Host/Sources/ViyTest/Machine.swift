import Foundation
import ViyCore
import ViyProtocol

/// Everything that `.vm(…)` was told.
struct MachineSpec: Sendable {
    var image: VMImage
    var newEachTest = false
    var newAfterFailure = false
    var keepOnFailure = false
    var network = false
    var record = false
    var start = MachineStart.boot
    var conditions: [VMCondition] = []
    var between: (@Sendable (VM) async throws -> Void)?
}

/// A copy of an image that runs for the tests.
final class Machine: Sendable {
    let host: Host, vm: VM
    private let lock: TestLock

    private init(host: Host, vm: VM, lock: TestLock) { self.host = host; self.vm = vm; self.lock = lock }

    static func start(_ spec: MachineSpec) async throws -> Machine {
        let host = try await blocking { try Host.find() }
        let lock = try await TestLock.take(host.home, patience: host.patience, desk: host.desk)
        try await blocking { host.sweep() }
        let image = try await spec.image.ready(host, lock)
        @Sendable func boot() async throws -> Machine {
            let machine = try await start(image, called: spec.image.base, network: spec.network, host, lock)
            do { try await VMCondition.apply(spec.conditions, to: machine.vm) } catch { await machine.remove(); throw error }
            return machine
        }
        guard spec.start == .saved else { return try await boot() }
        if let desk = host.desk { say("booting instead of going on from a saved desktop: on \(desk.mac.name) that is not possible yet"); return try await boot() }
        return try await saved(spec, image, host, lock, boot: boot)
    }

    /// `image` is what is copied, `base` what the person called it. With `saved` the image has a saved state, and the machine goes on from there.
    static func start(_ image: String, called base: String, network: Bool, saved: Bool = false, _ host: Host, _ lock: TestLock) async throws -> Machine {
        let name = "test-\(String(base.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.suffix(20)))-\(String(UInt32.random(in: 0..<(36 * 36 * 36 * 36)), radix: 36))"
        try await blocking {
            if host.desk != nil { try host.ask(.clone(image: image, name: name, base: base)); return }
            var copy = try host.home.clone(image, from: .images, to: name, state: saved, testOwner: .current)
            // The user of the VM is looked for by the name of the image, and a prepared one has another.
            if copy.meta.macAccount == nil { copy.meta.macAccount = "macos:\(base)"; try copy.save() }
        }
        do {
            let began = try await place(name, network, saved, host)
            let runner = host.connection(name, purpose: "steps")
            let s: VMStatus = try await runner.call("vm.state").decode()
            guard let os = (s.guest["session"]?.os ?? s.guest["root"]?.os).flatMap(OSVersion.init) else { throw VMTestError(message: "The guest tools of \(name) did not tell the version of macOS.") }
            let vm = VM(name: name, image: base, os: os, runner: runner, hasNetwork: network)
            if network { try await address(vm) }
            // What was installed just before the shutdown is on the disk, but macOS had no time to write down that it knows it.
            // A saved state has that behind it.
            if image != base, !saved { try await vm.register("/Applications") }
            await vm.mark()
            say("\(name) (macOS \(os)) \(saved ? "went on from a saved desktop" : "is ready") after \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
            try await vm.rememberPrograms()
            return Machine(host: host, vm: vm, lock: lock)
        } catch {
            try? await blocking { try host.remove(name) }
            throw error
        }
    }

    /// Starts it, and waits while macOS has no place for another VM. Answers when the start that worked began.
    private static func place(_ name: String, _ network: Bool, _ saved: Bool, _ host: Host) async throws -> Date {
        let end = Date().addingTimeInterval(host.patience)
        var told = false
        while true {
            let began = Date()
            do {
                try await blocking {
                    if saved { try host.home.goOn(name, executable: host.viy, network: network) } else { try host.ask(.start(name: name, network: network)) }
                }
                return began
            } catch let e as ViyError where e.code == .vmLimit {
                let others = host.running().filter { $0 != name }.joined(separator: ", ")
                guard Date() < end else { throw VMTestError(message: "No place became free in \(seconds(host.patience)): macOS allows two VMs at a time, and \(others) are running. Stop one: viy stop …. VIY_TEST_WAIT sets how long to wait.", cause: e) }
                if !told { told = true; say("waiting for a free place: \(others) are running") }
                try await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// The network of a VM comes some seconds after its desktop.
    static func address(_ vm: VM) async throws {
        let ok = try await vm.poll(60) { try await vm.exec(ExecRequest(command: ["/usr/sbin/ipconfig", "getifaddr", "en0"])).status == 0 ? true : nil }
        guard ok == true else { throw VMTestError(message: "\(vm.name) got no network address in a minute.") }
    }

    /// Applications of the user, also those without a Dock icon; not what macOS itself starts.
    static func programs(_ vm: VM) async throws -> [(pid: Int32, path: String)] {
        try await vm.exec(ExecRequest(command: ["/bin/ps", "-axo", "pid=,comm="])).output.split(separator: "\n").compactMap { line in
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let pid = Int32(parts[0]) else { return nil }
            let path = parts[1].trimmingCharacters(in: .whitespaces)
            guard path.contains(".app/Contents/MacOS/"), !path.contains(".appex/"), ["/Applications/", "/System/Applications/", "/Users/"].contains(where: path.hasPrefix) else { return nil }
            return (pid, path)
        }
    }

    /// Between two tests: ends what the last one opened and takes its rules for the network and its conditions away. Files and settings stay.
    func tidy(_ between: (@Sendable (VM) async throws -> Void)?) async throws {
        let first = vm.first
        let opened = try await Self.programs(vm).filter { !first.contains($0.pid) }
        if !opened.isEmpty {
            // Asking them to quit would bring questions about unsaved documents.
            _ = try await vm.exec(ExecRequest(command: ["/bin/kill", "-9"] + opened.map { "\($0.pid)" }))
            let pids = Set(opened.map(\.pid))
            _ = try await vm.poll(10) { try await Self.programs(vm).contains { pids.contains($0.pid) } ? nil : true }
        }
        if vm.hasNetwork {
            var c = NetworkChange(); c.reset = true
            _ = try await vm.runner.call("vm.net_set", c)
        }
        try await vm.conditionsBack()
        try await between?(vm)
        await vm.mark()
    }

    /// Whether the next test can use it.
    func answers() async -> Bool {
        guard let s: VMStatus = try? await vm.runner.call("vm.state", timeout: 10).decode() else { return false }
        return s.state == .guestReady && s.guest["session"] != nil && s.guest["root"] != nil && s.windows != nil && s.personInControl != true
    }

    func remove() async { do { try await blocking { [host, vm] in try host.remove(vm.name) } } catch { say("\(vm.name) was not deleted: \(error)") } }

    /// Saves its state and leaves it to the person: `viy start` goes on where the test failed.
    func keep() async throws {
        try await blocking { [host, vm] in _ = try host.ask(.keep(name: vm.name)) }
    }
}
