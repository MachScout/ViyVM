import Foundation
import MCP
import ViyCore
import ViyProtocol

/// Where the tools get their answers; a fake in tests.
protocol VMAccess: Sendable {
    func list() -> [VMSummary]
    func clone(_ source: String, to name: String, _ identity: IdentityChoice, state: Bool) throws
    func start(_ name: String, wait: Bool, fresh: Bool, network: Bool, recovery: Bool) throws
    func stop(_ name: String, force: Bool, save: Bool) throws
    /// The answer is what stays of it, if there is something to know.
    func delete(_ name: String) throws -> String?
    func state(_ name: String) throws -> (state: VMState, error: ViyError?)
    func credentials() throws -> [CredentialSummary]
    /// See `AccountNote`.
    func accountNote(_ name: String) -> String?
    func call(_ vm: String, _ method: String, _ params: JSONValue, timeout: Double) throws -> (result: JSONValue, data: Data?)
    /// Throws unless the rules for agents allow this; may ask the person first. For what no runner judges; `vm` is nil for a new one.
    func allow(_ kinds: [PolicyKind], vm: String?, _ what: String) throws
    /// The same for a file on this Mac. Call the answer right before writing.
    func allowWriting(_ path: String, vm: String) throws -> () throws -> Void
    /// The same for a project to build on this Mac.
    func allowBuilding(_ path: String, vm: String) throws -> @Sendable () throws -> Void
    /// Throws while macOS keeps the folder with the VMs closed; see `Home.checkAccess`.
    func check() throws
}

extension VMAccess {
    func accountNote(_ name: String) -> String? { nil }
    func allow(_ kinds: [PolicyKind], vm: String?, _ what: String) throws {}
    func allowWriting(_ path: String, vm: String) throws -> () throws -> Void { {} }
    func allowBuilding(_ path: String, vm: String) throws -> @Sendable () throws -> Void { {} }
    func check() throws {}
}

struct HomeAccess: VMAccess {
    static let client = "mcp-\(getpid())"
    let home: Home, executable: URL, client = Self.client, desk: HomeDesk
    init(_ home: Home, executable: URL, desk: HomeDesk) { self.home = home; self.executable = executable; self.desk = desk }
    /// For names such as `studio/test-1`. What has no runner to judge it, over there too, is judged by the rules that new VMs get here.
    private var far: FarAccess { FarAccess(client: client) }
    func check() throws { try home.checkAccess { throw $0 } }
    func list() -> [VMSummary] { home.list() + far.list() }
    func clone(_ source: String, to name: String, _ identity: IdentityChoice, state: Bool) throws {
        let s = try Mac.split(source), n = try Mac.split(name)
        if let mac = try FarAccess.pair(s, n) {
            try desk.pass([.make], vm: nil, far: name, "make the VM \(name) from \(source)")
            return try far.clone(mac, s.name, to: n.name, identity, state: state)
        }
        // What can't work is not worth a question.
        _ = try home.find(source)
        _ = try home.target(.vms, name)
        try allow([.make], vm: nil, "make the VM \(name) from \(source)")
        try home.clone(source, to: name, identity: identity, state: state)
    }
    func start(_ name: String, wait: Bool, fresh: Bool, network: Bool, recovery: Bool) throws {
        if case (let mac?, let vm) = try Mac.split(name) {
            try desk.pass([.power] + (network ? [.network] : []) + (fresh ? [.delete] : []), vm: nil, far: name, "start \(name)\(recovery ? " into macOS Recovery" : "")\(network ? " with network control" : "")\(fresh ? ", and delete its saved state" : "")")
            return try far.start(mac, vm, wait: wait, fresh: fresh, network: network, recovery: recovery)
        }
        let vm = try home.open(.vms, name), forgets = fresh && vm.savedAt != nil
        // Not left to `Home.start`: the VM may be off a moment later, and then it would start without an answer.
        if VMLock.isHeld(vm.url) { throw ViyError(.vmInUse, "\"\(name)\" is already running.", hint: "See: viy list") }
        try allow([.power] + (network ? [.network] : []) + (forgets ? [.delete] : []), vm: name, "start \(name)\(recovery ? " into macOS Recovery" : "")\(network ? " with network control" : "")\(forgets ? ", and delete its saved state" : "")")
        try home.start(name, executable: executable, fresh: fresh, network: network, recovery: recovery, waitForGuest: wait)
    }
    func stop(_ name: String, force: Bool, save: Bool) throws {
        if case (let mac?, let vm) = try Mac.split(name) {
            try desk.pass([.power], vm: nil, far: name, "stop \(name)")
            return try far.stop(mac, vm, force: force, save: save)
        }
        try home.stop(name, force: force, save: save, client: client)
    }
    func delete(_ name: String) throws -> String? {
        if case (let mac?, let vm) = try Mac.split(name) {
            try desk.pass([.delete], vm: nil, far: name, "delete \(name)")
            try far.delete(mac, vm); return nil
        }
        let vm = try home.open(.vms, name)
        if VMLock.isHeld(vm.url) { throw ViyError(.vmInUse, "\"\(name)\" is running or being copied.", hint: "Stop it first.") }
        try allow([.delete], vm: name, "delete \(name)")
        try home.deleteVM(name)
        return AccountUse.afterDeleting(name, names: MacAccount.names(vm: name, vm.meta), home)
    }
    func allow(_ kinds: [PolicyKind], vm: String?, _ what: String) throws { try desk.pass(kinds, vm: vm, what) }
    func allowWriting(_ path: String, vm: String) throws -> () throws -> Void {
        guard try Mac.split(vm).mac == nil else { return try desk.passWriting(path, vm: nil) { _ = try desk.passFiles([FileUse(path, writes: true)], far: vm) } }
        return try desk.passWriting(path, vm: vm) { _ = try call(vm, HostFileRequest.method, JSONValue(encoding: HostFileRequest(path: path)), timeout: 30) }
    }
    func allowBuilding(_ path: String, vm: String) throws -> @Sendable () throws -> Void {
        try Mac.split(vm).mac == nil ? desk.passBuild(path, vm: vm) : desk.passBuild(path, vm: nil, far: vm)
    }
    func state(_ name: String) throws -> (state: VMState, error: ViyError?) {
        if case (let mac?, let vm) = try Mac.split(name) { return try far.state(mac, vm) }
        _ = try home.open(.vms, name); return home.state(name)
    }
    func credentials() throws -> [CredentialSummary] { try Credentials.store().list() + far.credentials() }
    func accountNote(_ name: String) -> String? {
        if case (let mac?, let vm)? = try? Mac.split(name) { return far.note(mac, vm) }
        return AccountNote.once(name, home)
    }
    /// A connection of its own for every call: a long wait must not hold up the others.
    func call(_ vm: String, _ method: String, _ params: JSONValue, timeout: Double) throws -> (result: JSONValue, data: Data?) {
        if case (let mac?, let name) = try Mac.split(vm) {
            let still = try desk.passFiles(Sorting.needs(method, params).compactMap(\.file), far: vm)
            return try far.call(mac, name, method, params, timeout: timeout, still: still)
        }
        return try VMClient(home: home, vm: vm, clientId: client).call(method, params, timeout: timeout)
    }
}

/// Runs the tools for one client. Everything here blocks; the server calls it on threads of its own.
final class ToolCalls: @unchecked Sendable {
    static let shown = 20
    private let access: any VMAccess
    private let client: String, journal: Journal?
    /// Last shown event of each VM.
    private var cursors: [String: String] = [:]
    /// The same for the network log, and where that log was before the last action: a request that a click caused is
    /// often over before the model starts to wait for it.
    private var networkShown: [String: String] = [:], networkBefore: [String: String] = [:]
    /// VMs without network control; only a new start changes that.
    private var noNetwork: Set<String> = []
    /// Reading events and moving the cursor is one step, or two answers could tell the same event.
    private let lock = NSLock()

    init(_ access: any VMAccess, client: String = "mcp", journal: Journal? = nil) { self.access = access; self.client = client; self.journal = journal }

    func run(_ name: String, _ arguments: [String: Value]) -> CallTool.Result {
        let began = Date(), r = answer(to: name, arguments)
        journal?.add(Self.entry(name, Arguments(arguments), r, client: client, began: began))
        return r
    }

    /// What was asked for in a VM is in the journal of that VM, cleaned of secrets that only its runner knows. Here is what it cost.
    static func entry(_ name: String, _ a: Arguments, _ r: CallTool.Result, client: String, began: Date) -> JournalEntry {
        let texts = r.content.compactMap(\.textValue)
        let pictures = r.content.compactMap { block -> JournalSize.Picture? in
            // Width and height stand at the same place in every PNG.
            guard case .image(let png, _, _, _) = block, png.count > 24 else { return nil }
            func number(_ at: Int) -> Int { png.dropFirst(at).prefix(4).reduce(0) { $0 << 8 | Int($1) } }
            return .init(width: number(16), height: number(20))
        }
        struct Failed: Decodable { var error: ViyError }
        let error = r.isError == true ? texts.first.flatMap { try? JSONDecoder().decode(Failed.self, from: Data($0.utf8)).error } : nil
        let own = ["vm_clone", "vm_start", "vm_stop", "vm_delete"].contains(name)
        return JournalEntry(time: began.timeIntervalSince1970, seconds: Date().timeIntervalSince(began), client: client, vm: a["vm"]?.string, action: name, params: own ? a.without("vm") : name == "vm_debug_run" ? DebugTools.told(a) : nil, error: error,
                            size: JournalSize(asked: json(a.all).count, text: texts.reduce(0) { $0 + $1.count }, pictures: pictures.isEmpty ? nil : pictures))
    }

    private func answer(to name: String, _ arguments: [String: Value]) -> CallTool.Result {
        let a = Arguments(arguments)
        // Methods without a running VM have no events.
        let vm = ["vm_list", "vm_clone", "vm_delete", "vm_stop", "vm_credentials"].contains(name) ? nil : a["vm"]?.string
        var content: [Tool.Content] = [], failed = false
        do {
            guard let tool = ToolList.all.first(where: { $0.name == name }) else { throw ViyError(.badRequest, "There is no tool \(name).") }
            let unknown = Schema.unknown(arguments, in: tool.inputSchema)
            guard unknown.isEmpty else {
                let known = tool.inputSchema.objectValue?["properties"]?.objectValue?.keys.sorted() ?? []
                throw ViyError(.badRequest, "\(name) has no argument \(unknown.joined(separator: ", ")).", hint: "It takes: \(known.joined(separator: ", ")).")
            }
            if a["vm"]?.string?.contains("/") != true { try access.check() }
            if !ToolPolicy.knows(name) { try access.allow([.system], vm: a["vm"]?.string, name) }
            // Before the action, so that what it causes is new.
            if let vm, name != "vm_start" { begin(vm); if Self.acting.contains(name), !(name == "vm_exec" && a["id"] != nil) { markNetwork(vm) } }
            content = try answer(name, a)
        } catch {
            failed = true
            let e = error as? ViyError ?? (error is DecodingError ? ViyError(.badRequest, "Bad arguments: \(Self.explain(error))") : ViyError(.internalError, "\(error)"))
            content = [.text(Self.json(["error": e]))]
        }
        if let vm, name != "vm_events", let news = news(vm) { content.append(.text(news)) }
        return CallTool.Result(content: content, isError: failed)
    }

    private func answer(_ name: String, _ a: Arguments) throws -> [Tool.Content] {
        func call(_ method: String, _ params: some Encodable, _ timeout: Double = 30) throws -> (result: JSONValue, data: Data?) {
            try access.call(a.need("vm"), method, JSONValue(encoding: params), timeout: timeout)
        }
        let rest = a.without("vm")
        switch name {
        case "vm_list": return [.text(Self.json(access.list()))]
        case "vm_clone":
            let identity: IdentityChoice = switch a["identity"]?.string {
            case nil, "automatic": .automatic
            case "keep": .keep
            case "new": .new
            case let ecid?: .ecid(try MachineIdentity.parseECID(ecid))
            }
            try access.clone(a.need("source"), to: a.need("name"), identity, state: a["state"]?.bool ?? true)
            let made = try a.need("name")
            return [.text((["Created \(made). Start it with vm_start."] + [access.accountNote(made)].compactMap { $0 }).joined(separator: "\n"))]
        case "vm_start":
            let vm = try a.need("vm")
            forget(vm)
            let recovery = a["recovery"]?.bool ?? false
            try access.start(vm, wait: a["wait"]?.bool ?? true, fresh: a["fresh"]?.bool ?? false, network: a["network"]?.bool ?? false, recovery: recovery)
            return [.text((["Started \(vm)\(recovery ? " into macOS Recovery. There are no guest tools here: use vm_screenshot, vm_input by coordinates and waits for a text" : "")."] + [access.accountNote(vm)].compactMap { $0 }).joined(separator: "\n"))]
        case "vm_pause":
            let vm = try a.need("vm")
            switch try a.need("action") {
            case "pause": _ = try call("vm.pause", JSONValue.object([:]), Home.pausePatience); return [.text("Paused \(vm).")]
            case "resume": _ = try call("vm.resume", JSONValue.object([:]), Home.pausePatience); return [.text("\(vm) goes on.")]
            case let other: throw ViyError(.badRequest, "action is pause or resume, not \(other).")
            }
        case "vm_stop":
            let vm = try a.need("vm")
            let save = a["save"]?.bool ?? false, force = a["force"]?.bool ?? false
            guard !(save && force) else { throw ViyError(.badRequest, "Use either save or force.") }
            try access.stop(vm, force: force, save: save)
            forget(vm)
            return [.text(save ? "Saved \(vm). vm_start goes on from here." : "Stopped \(vm).")]
        case "vm_delete": return [.text((["Deleted \(try a.need("vm"))."] + [try access.delete(a.need("vm"))].compactMap { $0 }).joined(separator: "\n"))]
        case "vm_state":
            let vm = try a.need("vm"), (state, error) = try access.state(vm)
            if state.isOff { return [.text(Self.json(VMSummary(name: vm, kind: "vm", state: state.rawValue, error: error)))] }
            return [.text((try call("vm.state", ["all": a["all"]?.bool ?? false, "address": true]).result.decode() as VMStatus).lines.joined(separator: "\n"))]
        case "vm_screenshot":
            var r = ScreenshotRequest(region: try a["region"]?.decode(), maxWidth: try a["maxWidth"]?.decode())
            if let window = a["window"]?.string {
                guard r.region == nil else { throw ViyError(.badRequest, "Give either window or region.") }
                r.region = try (call("vm.state", ["all": true]).result.decode() as VMStatus).region(ofWindow: window)
            }
            let file = try a["file"]?.string.map { file in
                let url = URL(filePath: (file as NSString).expandingTildeInPath)
                guard file.hasPrefix("/") || file.hasPrefix("~/"), url.pathExtension.lowercased() == "png" else { throw ViyError(.badRequest, "file must be a whole path on this Mac that ends in .png.") }
                return (url: url, still: try access.allowWriting(url.path, vm: a.need("vm")))
            }
            let (info, png) = try call("vm.screenshot", r)
            guard let png else { throw ViyError(.captureFailed, "The runner sent no picture.") }
            let i: ScreenshotInfo = try info.decode()
            struct Info: Encodable { var width, height: Int; var region: Rect; var scale: Double; var file: String? }
            let old = i.frozen.map { [Tool.Content.text(FrozenPictures.warning($0))] } ?? []
            if let (url, still) = file {
                try still()
                do { try png.write(to: url, options: .withoutOverwriting) } catch { throw ViyError(.badRequest, "Can't write \(url.path): \(error.localizedDescription)") }
                return [.text(Self.json(Info(width: i.width, height: i.height, region: i.region, scale: i.scale, file: url.path)))] + old
            }
            return [.image(png, mimeType: "image/png"), .text(Self.json(Info(width: i.width, height: i.height, region: i.region, scale: i.scale)))] + old
        case "vm_input":
            struct Input: Codable { var actions: [InputAction] }
            let input: Input = try rest.decode()
            let hint = pauseHint(input.actions)
            return try watched(a) {
                let r: InputResult = try call("vm.input", input, input.actions.patience).result.decode()
                return (["Done."] + r.lines + (hint.map { [$0] } ?? [])).joined(separator: "\n")
            }
        case "vm_changes":
            let r: ChangesRequest = try rest.decode()
            return [.text((try call("vm.changes", r, (r.wait ?? 0) + 30).result.decode() as ScreenChanges).lines.joined(separator: "\n"))]
        case "vm_record":
            var r: RecordingRequest = try rest.decode()
            r.path = r.path.map { ($0 as NSString).expandingTildeInPath }
            switch try a.need("action") {
            case "start": return [.text(Self.json(try call("vm.record_start", r).result))]
            case "stop": return [.text(Self.json(try call("vm.record_stop", JSONValue.object([:]), 60).result))]
            case let other: throw ViyError(.badRequest, "action is start or stop, not \(other).")
            }
        case "vm_elements":
            let list: ElementList = try call("vm.elements", rest.decode() as ElementsRequest, 60).result.decode()
            return [.text(list.elements.isEmpty ? (list.lines + ["no elements"]).joined(separator: "\n") : list.lines.joined(separator: "\n"))]
        case "vm_element_action":
            let r: ElementActionRequest = try rest.decode()
            guard (r.action == .setValue) == (r.value != nil) else { throw ViyError(.badRequest, r.action == .setValue ? "set_value needs a value." : "Only set_value takes a value.") }
            return try watched(a) {
                let out: ElementActionResult = try call("vm.element_action", r, 60).result.decode()
                return ([out.outcome.rawValue] + (out.element.map { [$0.line] } ?? [])).joined(separator: "\n")
            }
        case "vm_events": return [.text(try events(a.need("vm"), rest.decode()))]
        case "vm_wait_for":
            var r: WaitRequest = try rest.decode()
            // What happened after the last shown event is news to the model, so it counts.
            let vm = try a.need("vm"), network = r.conditions.contains { $0.kind == .connection || $0.kind == .lookup }
            if r.since == nil { r.since = cursor(vm) }
            if network { if networkMark(vm) == nil { markNetwork(vm) }; r.networkSince = networkMark(vm) }
            var out: WaitResult = try call("vm.wait_for", r, (r.timeout ?? 10) + 30).result.decode()
            // Found once; the next wait is for something new.
            if network, out.satisfied { markNetwork(vm) }
            let state = out.state?.lines
            out.state = nil
            return [.text(([Self.json(out)] + (state ?? [])).joined(separator: "\n"))]
        case "vm_network":
            let c: NetworkChange = try rest.decode(), s: NetworkStatus = try (c == NetworkChange() ? call("vm.net", c) : call("vm.net_set", c)).result.decode()
            return [.text(s.lines.joined(separator: "\n"))]
        case "vm_network_log": return [.text(try networkLog(a.need("vm"), rest.decode()))]
        case "vm_network_capture":
            switch try a.need("action") {
            case "start":
                let path = a["path"]?.string.map { ($0 as NSString).expandingTildeInPath }
                return [.text(Self.json(try call("vm.net_capture_start", path.map { ["path": $0] } ?? [:]).result))]
            case "stop": return [.text(Self.json(try call("vm.net_capture_stop", JSONValue.object([:])).result))]
            case let other: throw ViyError(.badRequest, "action is start or stop, not \(other).")
            }
        case "vm_credentials": return [.text(Self.json(try access.credentials()))]
        case "vm_type_credential": return [.text(Self.json(try call("vm.type_credential", rest.decode() as TypeCredentialRequest, 120).result))]
        case "vm_exec":
            let r: ExecRequest = try rest.decode()
            if r.id != nil || r.background == true {
                var s: CommandState = try call(r.method, r).result.decode()
                if r.id == nil { return [.text("\(s.id) runs in the background.")] }
                s.output = Self.short(s.output); s.errors = Self.short(s.errors)
                return [.text(Self.json(s))]
            }
            return [.text(Self.json(Self.short(try call(r.method, r, min(600, max(1, r.timeout ?? 30)) + 15).result.decode())))]
        case "vm_copy":
            var r: CopyRequest = try rest.decode()
            r.hostPath = (r.hostPath as NSString).expandingTildeInPath + (r.hostPath.hasSuffix("/") ? "/" : "")
            return [.text(Self.json(try call("vm.copy", r, 6 * 3600).result))]
        default:
            // Tools with a file of their own.
            var allowed = a, still: @Sendable () throws -> Void = {}
            if let path = ToolPolicy.writes[name].flatMap({ a[$0]?.string }) { try access.allowWriting((path as NSString).expandingTildeInPath, vm: a.need("vm"))() }
            if let key = ToolPolicy.builds[name] {
                let vm = try a.need("vm"), path = try DebugTools.check(a.need(key), a)
                // What can't work is not worth a question.
                try DebugRun.check(call("vm.state", DebugRun.question).result.decode())
                still = try access.allowBuilding(path, vm: vm)
                // Looked for again, a folder could have another project by now.
                allowed = a.with(key, path)
            }
            for file in ToolList.files { if let r = try XcodeProject.$still.withValue(still, operation: { try file.answer(name, allowed, { try call($0, $1, $2).result }) }) { return r } }
            throw ViyError(.internalError, "\(name) is not made yet.")
        }
    }

    /// The descriptions alone do not break the habit of pausing after every click, so the first answers say it once more.
    private func pauseHint(_ actions: [InputAction]) -> String? {
        let paused = actions.reduce(0) { if case .wait(let ms) = $1 { $0 + ms } else { $0 } }
        lock.lock(); defer { lock.unlock() }
        guard paused >= Self.longPause, pauseHints < 2 else { return nil }
        pauseHints += 1
        return "Hint: \(Double(paused) / 1000) s of this call were fixed pauses. {\"action\":\"wait\",\"for\":{\"kind\":\"still\"}} goes on as soon as the screen is at rest, and a click with element waits for its element by itself."
    }
    /// Milliseconds in one call.
    static let longPause = 1000
    private var pauseHints = 0

    /// Runs an action and, when asked, tells what it changed on the screen.
    private func watched(_ a: Arguments, _ action: () throws -> String) throws -> [Tool.Content] {
        guard a["changes"]?.bool == true else { return [.text(try action())] }
        let vm = try a.need("vm")
        // Without an earlier look the one right before the action is what to compare with.
        _ = try access.call(vm, "vm.changes", JSONValue(encoding: ChangesRequest(start: true)), timeout: 30)
        let done = try action()
        // The action is done: a failure now must not look as if it was not.
        do {
            let c: ScreenChanges = try access.call(vm, "vm.changes", JSONValue(encoding: ChangesRequest(wait: 1)), timeout: 30).result.decode()
            return [.text(done), .text(c.lines.joined(separator: "\n"))]
        } catch { return [.text(done), .text("The changes can't be read: \(error)")] }
    }

    // MARK: Events

    private func cursor(_ vm: String) -> String? { lock.lock(); defer { lock.unlock() }; return cursors[vm] }
    private func forget(_ vm: String) { lock.lock(); cursors[vm] = nil; networkShown[vm] = nil; networkBefore[vm] = nil; noNetwork.remove(vm); lock.unlock() }

    // MARK: Network

    private static let acting: Set = ["vm_input", "vm_element_action", "vm_type_credential", "vm_exec", "vm_copy", "vm_permission", "vm_debug_run"]
    private func networkMark(_ vm: String) -> String? { lock.lock(); defer { lock.unlock() }; return networkBefore[vm] }
    private func networkPage(_ vm: String, _ r: NetworkLogRequest) throws -> NetworkLogPage { try access.call(vm, "vm.net_log", JSONValue(encoding: r), timeout: 10).result.decode() }

    private func markNetwork(_ vm: String) {
        lock.lock(); defer { lock.unlock() }
        guard !noNetwork.contains(vm) else { return }
        do { networkBefore[vm] = try networkPage(vm, .init(limit: 1)).cursor } catch let e as ViyError where e.code == .networkControlOff { noNetwork.insert(vm) } catch {}
    }

    private func networkLog(_ vm: String, _ r: NetworkLogRequest) throws -> String {
        lock.lock(); defer { lock.unlock() }
        let own = r.since == nil && r.kind == nil && r.host == nil
        let p = try networkPage(vm, .init(since: r.since ?? networkShown[vm], kind: r.kind, host: r.host, limit: r.limit ?? 50))
        // As with events: a filter hides something, so it does not say what the model has seen.
        if own { networkShown[vm] = p.cursor }
        return ((p.lines.isEmpty ? ["nothing new"] : p.lines) + ["cursor \(p.cursor)"]).joined(separator: "\n")
    }

    private func page(_ vm: String, _ r: EventsRequest) throws -> EventsPage { try access.call(vm, "vm.events", JSONValue(encoding: r), timeout: 10).result.decode() }

    /// Sets the start for a VM this client has not spoken to yet: what happened before is not news.
    private func begin(_ vm: String) {
        lock.lock(); defer { lock.unlock() }
        if cursors[vm] == nil { cursors[vm] = try? page(vm, .init(limit: 1)).cursor }
    }

    /// New events for the end of an answer; nil when the VM can't tell.
    private func news(_ vm: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let p = try? page(vm, .init(since: cursors[vm], limit: Self.shown)) else { return nil }
        cursors[vm] = p.cursor
        return Self.text(p)
    }

    private func events(_ vm: String, _ r: EventsRequest) throws -> String {
        lock.lock(); defer { lock.unlock() }
        let own = r.since == nil && r.types == nil
        let p = try page(vm, .init(since: r.since ?? cursors[vm], limit: r.limit ?? 100, types: r.types))
        // A filter hides events, and an old cursor shows known ones: neither says what the model has seen.
        if own { cursors[vm] = p.cursor }
        return Self.text(p)
    }

    static func text(_ p: EventsPage) -> String {
        let head = p.events.isEmpty ? "No new events" : "New events" + (p.remaining > 0 ? " (\(p.remaining) more, see vm_events)" : "")
        return (["\(head); cursor \(p.cursor)"] + p.events.map(\.line)).joined(separator: "\n")
    }

    // MARK: Text

    /// A model has no use for a megabyte of output.
    static func short(_ s: String, limit: Int = 30_000) -> String {
        s.count <= limit ? s : s.prefix(limit / 2) + "\n… \(s.count - limit) characters left out; write the output to a file to see all of it …\n" + s.suffix(limit / 2)
    }
    static func short(_ r: ExecResult) -> ExecResult {
        var r = r
        r.output = short(r.output); r.errors = short(r.errors)
        return r
    }

    static func json(_ v: some Encodable) -> String {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? e.encode(v)) ?? Data(), as: UTF8.self)
    }

    static func explain(_ error: any Error) -> String {
        guard let e = error as? DecodingError else { return "\(error)" }
        func path(_ c: DecodingError.Context) -> String { let p = c.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: "."); return p.isEmpty ? "" : " in \(p)" }
        return switch e {
        case .keyNotFound(let k, let c): "\(k.stringValue) is missing\(path(c))"
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): c.debugDescription + path(c)
        @unknown default: "\(e)"
        }
    }

    struct Arguments {
        let all: [String: JSONValue]
        init(_ a: [String: Value]) { all = (try? JSONValue(encoding: a).decode()) ?? [:] }
        private init(all: [String: JSONValue]) { self.all = all }
        func with(_ k: String, _ v: String) -> Self { Self(all: all.merging([k: .string(v)]) { $1 }) }
        subscript(_ k: String) -> JSONValue? { all[k] == .null ? nil : all[k] }
        func need(_ k: String) throws -> String {
            guard let s = self[k]?.string, !s.isEmpty else { throw ViyError(.badRequest, "\(k) is missing.") }
            return s
        }
        func without(_ k: String) -> JSONValue { .object(all.filter { $0.key != k && $0.value != .null }) }
    }
}
