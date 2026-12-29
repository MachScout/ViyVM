import AppKit
import Synchronization
import ViyCore
import ViyProtocol

/// `viy run`: the process of one VM.
public enum Runner {
    /// Takes over the main thread and ends the process with the VM.
    @MainActor public static func run(_ name: String, home: Home, options: StartOptions = .init()) throws -> Never {
        var bundle = try home.open(.vms, name)
        let lock: VMLock
        do { lock = try home.lockForRunning(bundle, fresh: options.fresh) } catch let e as ViyError {
            // The record belongs to whoever holds the lock.
            if e.code != .vmInUse { RunRecord(state: .failed, error: e).write(bundle.url) }
            throw e
        }
        let url = bundle.url
        do {
            // Read again: before the lock it could be changed.
            bundle = try VMBundle(url: url); try bundle.settleDisk()
            let changed = options.fresh && home.takeOwnIdentity(&bundle)
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            NSWindow.allowsAutomaticWindowTabbing = false
            // Without this the system slows down a process with no visible window.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Running a virtual machine")
            let host = try VMHost(bundle, options: options)
            let quit = QuitGuard(host)
            app.delegate = quit
            let journal = RunnerJournal(bundle, home: home)
            host.journal = journal
            let policy = PolicyDesk(bundle, home: home, names: { [weak host] in host?.accountNames($0) ?? [$0] }) { [weak host] in
                var e = $0
                // A path comes from the agent, and may hold anything.
                if let host { e.params = e.params.map(host.redactor.clean) }
                journal.add(e)
            }
            host.policy = policy
            policy.show = { [weak host] in host?.screenWindow.show(questions: $0) }
            host.onState = { RunRecord(state: $0).write(url); policy.set(closed: ![.starting, .running, .guestReady, .paused].contains($0)) }
            host.onRecovery = { RunRecord(state: .running, recoveryShown: true).write(url) }
            let server = try ClientServer(path: home.socketURL(name).path) { request, client in
                let who = client.clientId ?? "client", began = Date(), request = PolicyDesk.honest(request, who), hits = HitLog.wants(request, client: who) ? HitLog() : nil
                do {
                    var reply = try await HitLog.$current.withValue(hits) { try await Methods.handle(request, host, client: who) }
                    reply.result = await host.redactor.clean(reply.result)
                    await journal.add(request, params: host.redactor.clean(request.params), client: who, since: began, result: reply.result, hits: hits)
                    return reply
                } catch {
                    let e = error is DecodingError ? error : await host.redactor.clean(error)
                    await journal.add(request, params: host.redactor.clean(request.params), client: who, since: began, error: e, hits: hits)
                    throw e
                }
            }
            let folder = RunRecord.folder(url), diskIsGone = Atomic(false)
            host.onEnd = { error in
                server.close()
                let record = RunRecord(state: error == nil ? host.state : .failed, error: error), gone = diskIsGone.load(ordering: .relaxed)
                if !gone { record.write(url) }
                if let error { log("\(error)") }
                Task {
                    // Time for the answer to `vm.stop` to leave.
                    if gone { await record.write(url, whenBack: folder) } else { try? await Task.sleep(for: .milliseconds(200)) }
                    journal.end(error); exit(error == nil ? 0 : 1)
                }
            }
            let disk = DiskWatch(url) { [weak host] in
                diskIsGone.store(true, ordering: .relaxed)
                // Whatever may hang without the disk, the process ends.
                DispatchQueue.global().asyncAfter(deadline: .now() + 45) { exit(1) }
                Task { await host?.diskWentAway() }
            }
            TextRecognizer.shared.warmUp()
            log("viy \(viyVersion), VM \(name), \(host.width)×\(host.height)")
            if changed { log("another copy of the same saved VM is running, so this one has a new network address") }
            Task {
                do {
                    try await host.start(options)
                    Speech.listen { host.screenWindow.relabel() }
                    if options.showWindow { host.screenWindow.show(); host.beginSetup() }
                } catch {
                    let e = error as? ViyError ?? ViyError(.vmFailed, "\(error)")
                    host.onEnd(e)
                }
            }
            let owner = bundle.meta.testOwner.map(host.watchOwner)
            withExtendedLifetime((owner, lock, activity, host, server, quit, disk)) { app.run() }
            exit(0)
        } catch {
            RunRecord(state: .failed, error: error as? ViyError ?? ViyError(.vmFailed, "\(error)")).write(bundle.url)
            throw error
        }
    }
}

/// What clients can ask of a running VM.
enum Methods {
    private struct Input: Decodable { var actions: [InputAction] }
    private struct Stop: Decodable { var force, save: Bool? }

    /// `person` marks a request of the person at the Mac, made in ViyVM.app. It keeps agents and people apart; it is no protection.
    @MainActor static func handle(_ request: Request, _ host: VMHost, client: String = "client") async throws -> Reply {
        try PermissionMethods.refuse(request.method); try UpdateMethods.refuse(request)
        let request = PolicyDesk.honest(request, client), person = request.params["person"]?.bool == true
        func mayAct() throws {
            try Paused.refuse(request.method, host.state)
            if !person, Control.acts(request) { try host.agentActs() }
        }
        try mayAct()
        func answer(_ request: Request) async throws -> Reply {
            do { return try await Self.answer(request, host, client) } catch let e as ViyError where e.code == .guestNotConnected && host.inRecovery { throw VMHost.recoveryRefusal }
        }
        guard let policy = host.policy, Asker.isJudged(client) else { return try await Control.$trusted.withValue(person) { try await answer(request) } }
        let passed = try await policy.pass(request, client: client, details: host.redactor.clean(InputAction.told(request.params)), look: { try await CredentialMethods.look(request.params.decode(), host) }, clean: { host.redactor.clean($0) })
        // While a question was open a person may have taken control, or System Settings may be at work.
        try PermissionMethods.refuse(request.method); try UpdateMethods.refuse(request); try mayAct()
        return try await PolicyDesk.$still.withValue(passed.still) { try await CredentialMethods.$allowed.withValue(passed.place) { try await Control.$trusted.withValue(false) { try await answer(request) } } }
    }

    @MainActor private static func answer(_ request: Request, _ host: VMHost, _ client: String) async throws -> Reply {
        switch request.method {
        case "vm.state":
            let all = request.params["all"]?.bool == true
            var s = await host.status(brief: request.params["brief"]?.bool == true, all: all, address: request.params["address"]?.bool == true)
            if request.params["methods"]?.bool == true { s.methods = ExecRequest.methods.sorted() }
            return Reply(try JSONValue(encoding: all ? s : s.withoutCovered))
        case "vm.changes": return Reply(try JSONValue(encoding: await ChangeMethods.changes(request.params.decode(), client: client, host)))
        case "vm.record_start": return Reply(try JSONValue(encoding: await host.startRecording(request.params.decode())))
        case "vm.record_stop": return Reply(try JSONValue(encoding: await host.stopRecording()))
        case "vm.events": return Reply(try JSONValue(encoding: host.events.page(request.params.decode())))
        case let name where ExecRequest.methods.contains(name):
            let r: ExecRequest = try request.params.decode()
            guard r.method == name else { throw ViyError(.badRequest, "This request belongs to \(r.method), not to \(name).") }
            let (method, params, timeout) = try CommandMethods.plan(r, host.guest.parts[.root]?.hello)
            return Reply(try await CommandMethods.run(method, params, timeout, host))
        case "vm.wait_for":
            let r = try await Waiter(source: host).wait(request.params.decode())
            if let hits = HitLog.current { for f in r.found { if let e = f.element { await hits.ref(e.ref, host, f.condition + 1) } } }
            return Reply(try JSONValue(encoding: r))
        case "vm.copy": return Reply(try await FileMethods.copy(request.params, host))
        case "vm.update_tools": return Reply(try await FileMethods.updateTools(request.params, host))
        case "vm.elements": return Reply(try await ElementMethods.elements(request.params, host))
        case "vm.element_action": return Reply(try await ElementMethods.act(request.params, host))
        case "vm.type_credential": return Reply(try await CredentialMethods.type(request.params, host))
        case "vm.permission": return Reply(try await PermissionMethods.change(request.params, host))
        case "vm.request_accessibility": return Reply(try await host.guest.call(.session, "accessibility.request"))
        case "vm.apply_settings": return Reply(try await host.guest.call(.root, "settings.apply", timeout: 90))
        case "vm.screenshot":
            let shot = try await host.screenshot(request.params.decode())
            return Reply(try JSONValue(encoding: shot.info), data: shot.png)
        case "vm.input":
            let input: Input = try request.params.decode()
            return Reply(try JSONValue(encoding: await host.perform(input.actions)))
        case "vm.net", "vm.net_log", "vm.net_capture_start", "vm.net_capture_stop":
            guard let net = host.network else { throw NetworkControl.off }
            switch request.method {
            case "vm.net": return Reply(try JSONValue(encoding: net.status()))
            case "vm.net_log": return Reply(try JSONValue(encoding: net.log(request.params.decode())))
            case "vm.net_capture_start": return Reply(try JSONValue(encoding: net.startCapture((request.params.decode() as CaptureRequest).path, vm: host.bundle)))
            default: return Reply(try JSONValue(encoding: net.stopCapture()))
            }
        case "vm.net_set": return Reply(try JSONValue(encoding: await host.changeNetwork(request.params.decode())))
        case "vm.show": host.screenWindow.show(); return Reply()
        case "vm.show_events": host.screenWindow.showEvents(); return Reply()
        case "vm.hide": host.screenWindow.hide(); return Reply()
        #if DEBUG
        case "debug.person": return Reply(try await PersonForTests.act(request.params, host))
        case "debug.window": return Reply(.object([:]), data: try await PersonForTests.picture(host))
        #endif
        case "vm.pause": try await host.pause(); return Reply()
        case "vm.resume": try await host.resume(); return Reply()
        case "vm.stop":
            let stop: Stop = try request.params.decode()
            if stop.save == true {
                guard stop.force != true else { throw ViyError(.badRequest, "Use either save or force.") }
                try await host.save()
            } else { try await host.stop(force: stop.force ?? false) }
            return Reply()
        default:
            guard let file = file(request.method) else { throw ViyError(.badRequest, "Unknown method \(request.method).") }
            return try await file.answer(request, host, client)
        }
    }
}
