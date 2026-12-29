import Foundation
import Synchronization
import ViyCore
import ViyProtocol

/// The rules for agents in a real VM: what is forbidden is not done, what is asked waits for the person at the window, and all of it is in the journal.
/// The person is played through `debug.person`, so the question comes up on this Mac for some seconds. The Mac needs a session with a screen.
func policyChecks(_ home: Home, _ image: String) throws {
    let name = LiveVM.name("policy", image), copy = name + "-copy"
    let folder = URL(filePath: "/private/tmp/viy-policy-\(getpid())"), allowed = folder.appending(path: "allowed"), files = FileManager.default
    try files.createDirectory(at: allowed, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }

    try withVM(LiveVM(home: home, image: image, name: name)) { vm in
        try vm.start(waitForGuest: true); try vm.waitDesktop()
        let agent = "mcp-\(getpid())"
        // Short on purpose: only the signs of life from the runner keep a call alive while the person thinks.
        @Sendable func call(_ method: String, _ p: [String: JSONValue] = [:]) throws { _ = try VMClient(home: home, vm: name, clientId: agent).call(method, .object(p), timeout: 6) }
        @Sendable func run(_ shell: String) throws { try call("vm.exec", ["shell": .string(shell)]) }
        func rules(_ f: (inout Policy) -> Void) throws { try home.changePolicy(name) { $0 = Policy(); f(&$0) } }
        func expect(_ what: String, _ code: ViyError.Code?, _ body: () throws -> Void) throws {
            let got = vm.code(body)
            guard got == code else { throw Failure("\(what): \(got?.rawValue ?? "done"), expected \(code?.rawValue ?? "done")") }
            vm.log("\(what): \(got?.rawValue ?? "done")")
        }
        /// The person answers after some seconds; the panel does not listen in the first moment.
        func answered(_ a: Question.Answer?, after seconds: UInt32 = 2, _ body: @escaping @Sendable () throws -> Void) throws {
            let failure = Mutex<(any Error)?>(nil), done = DispatchSemaphore(value: 0), box = Shared(failure)
            Thread.detachNewThread { do { try body() } catch { box.value.withLock { $0 = error } }; done.signal() }
            _ = try vm.until("the question", 10) { QuestionBox(home).open().contains { $0.vm == name } ? true : nil }
            sleep(seconds)
            if let a { try vm.client.call("debug.person", ["what": "answer", "answer": a.rawValue]) }
            guard done.wait(timeout: .now() + 60) == .success else { throw Failure("the call did not end after the answer") }
            if let e = box.value.withLock({ $0 }) { throw e }
        }

        try expect("without rules", nil) { try run("true") }

        try rules { $0 = Policy(.looking) }
        for m in ["vm.input", "vm.exec", "vm.exec_root", "vm.stop"] { try expect("only looking, \(m)", .notAllowed) { try call(m, ["person": .bool(true)]) } }
        try expect("only looking, a picture", nil) { try call("vm.screenshot") }
        try vm.input(.key("escape")); vm.log("the person and the checks are not held back")

        try rules { $0[.commands] = .ask }
        try expect("asked, once, after 9 seconds", nil) { try answered(.once, after: 9) { try run("touch /tmp/viy-once") } }
        try expect("asked, no", .notApproved) { try answered(.no) { try run("touch /tmp/viy-no") } }
        let there: ExecResult = try vm.client.call("vm.exec", ["shell": "ls /tmp | grep ^viy-"]).result.decode()
        guard there.output.trimmingCharacters(in: .whitespacesAndNewlines) == "viy-once" else { throw Failure("not the allowed command alone was run: \(there.output)") }
        try expect("the same again is not asked", .notApproved) { try run("touch /tmp/viy-no") }
        try expect("asked, until it stops", nil) { try answered(.run) { try run("true") } }
        try expect("no question any more", nil) { try run("echo two") }
        try home.changePolicy(name) { $0.set(.commands, .ask) }
        try expect("asked again after a new rule", nil) { try answered(.once) { try run("echo three") } }

        try rules { $0.folders = [allowed.path] }
        func fetch(_ to: String) throws { try call("vm.copy", ["direction": .string("from_vm"), "hostPath": .string(to), "vmPath": .string("/etc/hosts")]) }
        try expect("a file into the allowed folder", nil) { try fetch(allowed.path + "/hosts") }
        try expect("a file beside it", .notAllowed) { try fetch(folder.path + "/hosts") }
        try files.createSymbolicLink(at: allowed.appending(path: "way"), withDestinationURL: folder)
        try expect("through a link out of it", .notAllowed) { try fetch(allowed.path + "/way/hosts") }
        guard !files.fileExists(atPath: folder.path + "/hosts") else { throw Failure("a file came where it may not") }
        try rules { _ in }
        try expect("the rules themselves", .notAllowed) { try fetch(home.bundleURL(.vms, name).path + "/policy.json") }

        try rules { $0[.network] = .deny; $0[.commands] = .ask }
        try expect("switched off with an open question", .notApproved) {
            let stopper = Thread { sleep(3); try? home.stop(name) }
            stopper.start()
            try answered(nil, after: 0) { try run("sleep 1") }
        }
        _ = try vm.until("the end of the VM", 60) { try VMLock.isHeld(home.bundleURL(.vms, name)) ? nil : true }

        if (try? home.find(copy)) != nil { try home.deleteVM(copy) }
        try home.clone(name, to: copy); defer { try? home.deleteVM(copy) }
        let inherited = try home.policy(copy)
        guard inherited[.network] == .deny, inherited[.commands] == .ask else { throw Failure("the copy has other rules") }

        guard let f = home.journals(of: name).first else { throw Failure("no journal of \(name)") }
        let all = try f.entries().filter { $0.action.hasPrefix("policy") }, answers = all.compactMap { $0.params?["answer"]?.string }
        for e in all { print("  " + e.line()) }
        guard Set(answers).isSuperset(of: ["deny", "once", "no", "run", "ending"]), all.contains(where: { $0.action == "policy.rules" }) else { throw Failure("the journal misses decisions: \(answers)") }
    }
}

private final class Shared: Sendable { let value: Mutex<(any Error)?>; init(_ v: consuming sending Mutex<(any Error)?>) { value = v } }
