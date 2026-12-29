import Foundation
import ViyCore
import ViyProtocol

/// What conditions are checked against; the VM, or a fake in tests.
@MainActor protocol WaitSource {
    func status(brief: Bool) async -> VMStatus
    func elements(_ r: ElementsRequest) async throws -> ElementList
    /// Also small ones on a large screen. May end as soon as what was found is `enough`.
    func texts(in region: Rect?, enough: @escaping @Sendable ([RecognizedText]) -> Bool) async throws -> [RecognizedText]
    var events: EventLog { get }
    /// Nil without network control.
    var networkCursor: String? { get }
    func network(_ c: WaitCondition, since: String) throws -> WaitFound?
    /// A small picture of the screen for `Stillness`, and how many cells are in a row; nil when there is none now.
    func glance() async -> (cells: [UInt8], columns: Int)?
    func act(_ r: ElementActionRequest) async throws
    /// Which keys give which characters there now.
    func keyboard() async -> Keyboard
    /// An element as clients may see it.
    func shown(_ e: ElementInfo) -> ElementInfo
    func command(_ r: CommandRequest) async throws -> CommandState
    /// Throws when nothing can come any more, because the VM is paused.
    func canCome() throws
    /// Throws when the guest tools are too old for it.
    func canPaste() throws
    /// Puts a text on the guest's pasteboard until `takeBack`.
    func lend(_ text: String) async throws
    func takeBack(within: Double) async throws -> PasteResult
    /// Where a path in the VM leads. It does not have to be there.
    func resolve(_ path: String) async throws -> PanelPlace
}

extension WaitSource {
    func texts(in region: Rect?) async throws -> [RecognizedText] { try await texts(in: region) { _ in false } }
}

extension WaitSource { func canCome() throws {} }

/// Checks at once, then after every event and every half second. Running out of time is an answer, not an error.
@MainActor struct Waiter {
    let source: any WaitSource
    var interval = 0.5

    func wait(_ r: WaitRequest) async throws -> WaitResult {
        guard (1...20).contains(r.conditions.count) else { throw ViyError(.badRequest, "Give 1 to 20 conditions.") }
        try r.conditions.forEach(Self.check)
        let timeout = r.timeout ?? 10
        // Nothing else takes minutes.
        let commands = r.conditions.enumerated().filter { $0.element.kind == .command }, most = commands.isEmpty ? 60.0 : 600
        guard (0...most).contains(timeout) else { throw ViyError(.badRequest, "timeout must be 0 to \(Int(most)) seconds.") }
        // Fixed before the first check, so that nothing in between is lost. A bad cursor is told at once.
        var cursor = r.since ?? source.events.cursor
        _ = try source.events.page(.init(since: cursor, limit: 1))
        let net = r.networkSince ?? source.networkCursor
        // An event happened once and stays true; everything else has to hold now.
        var happened: [Int: WaitFound] = [:]
        let began = ContinuousClock.now
        func passed() -> Double { let d = ContinuousClock.now - began; return ((Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) * 100).rounded() / 100 }
        // Parts of the screen whose texts were read once, and why others were not.
        var read: Set<Rect?> = [], unread: [Rect?: ViyError] = [:]
        var stillness: Stillness?
        func glance() async {
            guard r.conditions.contains(where: { $0.kind == .still }), let g = await source.glance() else { return }
            if stillness == nil { stillness = Stillness(columns: g.columns) }
            stillness!.look(g.cells, at: passed())
        }

        while true {
            try source.canCome()
            let seen = source.events.cursor, looked = passed()
            await glance()
            var remaining = 1
            while remaining > 0 {
                let page = try source.events.page(.init(since: cursor, limit: 1000))
                cursor = page.cursor; remaining = page.remaining
                for (i, c) in r.conditions.enumerated() where c.kind == .event && happened[i] == nil {
                    if let e = page.events.first(where: { fits($0.event, c) }) { happened[i] = WaitFound(condition: i, event: e) }
                }
            }
            // Always asked, also behind a condition that does not hold yet: one that can't come true any more ends the wait.
            var failed: ViyError?
            for (i, c) in commands where happened[i] == nil {
                do { happened[i] = try await Self.command(c, source).map { WaitFound(condition: i, command: $0) } } catch let e as ViyError where e.code == .commandEnded { failed = failed ?? e } catch let e as ViyError where e.code == .timeout {}
            }
            var now = Now(source: source, conditions: r.conditions, any: r.mode == .any)
            var found: [WaitFound] = [], missing: WaitCondition?
            for (i, c) in r.conditions.enumerated() {
                if c.kind == .connection || c.kind == .lookup {
                    guard let net else { throw NetworkControl.off }
                    if happened[i] == nil, var f = try source.network(c, since: net) { f.condition = i; happened[i] = f }
                }
                let f = switch c.kind {
                case .event, .connection, .lookup, .command: happened[i]
                case .still: stillness?.isStill == true ? WaitFound(condition: i) : nil
                default: try await now.look(c, i)
                }
                if let f { found.append(f) }
                // One missing is enough to go on waiting; reading the screen for the others would be wasted.
                else if r.mode != .any { missing = c; break }
                if r.mode == .any, !found.isEmpty { break }
            }
            read.formUnion(now.read); unread.merge(now.unread) { $1 }
            if r.mode == .any ? !found.isEmpty : found.count == r.conditions.count { return WaitResult(satisfied: true, seconds: passed(), found: found) }
            if let failed { throw failed }
            // "Not there" would be a guess about a text whose place could never be read.
            if passed() >= timeout, let c = (r.mode == .any ? r.conditions : [missing].compactMap { $0 }).first(where: { $0.kind == .text && !read.contains($0.region) && unread[$0.region] != nil }) { throw unread[c.region]! }
            if passed() >= timeout { return WaitResult(satisfied: false, seconds: passed(), found: found, state: await source.status(brief: false)) }
            // A look that takes long is not repeated all the time.
            let next = min(passed() + max(interval, min(0.5, passed() - looked)), timeout), was = stillness?.isStill
            while passed() < next, source.events.cursor == seen, stillness?.isStill == was {
                try await Task.sleep(for: .milliseconds(25))
                await glance()
            }
        }
    }

    nonisolated static func check(_ c: WaitCondition) throws {
        func need(_ ok: Bool, _ what: String) throws { if !ok { throw ViyError(.badRequest, "A condition of the kind \(c.kind.rawValue) needs \(what).") } }
        switch c.kind {
        case .window: try need(c.app != nil || c.title != nil || c.id != nil, "app, title or id")
        case .element: try need(!c.target.isEmpty, "role, name, value, id or row")
        case .event: try need(c.event != nil, "event"); try need(c.gone != true, "no gone")
        case .text: try need(c.text?.isEmpty == false, "text")
        case .app: try need(c.app != nil, "app")
        case .connection, .lookup: try need(c.host != nil, "host"); try need(c.gone != true, "no gone")
        case .still: try need(c.gone != true, "no gone")
        case .command: try need(c.id?.isEmpty == false, "id"); try need(c.gone != true, "no gone"); try need(c.text != "", "a text that is not empty, or none")
        }
    }

    /// Characters from the end of the output that an answer tells.
    nonisolated static let commandTail = 2000

    /// Nil while it has to be waited for. An unknown command is an error, and so is one that ended without the text.
    private static func command(_ c: WaitCondition, _ source: any WaitSource) async throws -> CommandState? {
        let s = try await source.command(CommandRequest(id: c.id!, text: c.text, tail: commandTail))
        guard c.text != nil else { return s.running ? nil : s }
        if s.found == true { return s }
        guard !s.running else { return nil }
        throw ViyError(.commandEnded, "\(s.line), without \"\(c.text!.prefix(80))\" in its output.\(s.lastLines(1000).map { " The end of it:\n\($0)" } ?? " It wrote nothing.")")
    }

    private func fits(_ e: GuestEvent, _ c: WaitCondition) -> Bool {
        e.type == c.event && (c.app == nil || Self.same(e.app ?? e.window?.app, c.app!)) && (c.title == nil || Self.has(e.window?.title, c.title!))
    }

    static func same(_ a: AppInfo?, _ name: String) -> Bool {
        a?.isCalled(name) == true
    }
    nonisolated static func has(_ text: String?, _ part: String) -> Bool { text?.range(of: part, options: [.caseInsensitive, .diacriticInsensitive]) != nil }

    nonisolated static func text(_ v: JSONValue?) -> String? {
        switch v {
        case .string(let s): s
        case .int(let i): "\(i)"
        case .double(let d): "\(d)"
        case .bool(let b): "\(b)"
        default: nil
        }
    }

    /// One look at the VM: each thing is read at most once, however many conditions ask for it.
    @MainActor private struct Now {
        let source: any WaitSource
        private var status: VMStatus?
        private var lists: [String: ElementList?] = [:]
        private var texts: [Rect?: [RecognizedText]] = [:]
        /// Where texts were read in this look, and why they were not elsewhere.
        private(set) var read: Set<Rect?> = [], unread: [Rect?: ViyError] = [:]
        private let r: [WaitCondition], any: Bool
        init(source: any WaitSource, conditions: [WaitCondition], any: Bool) { self.source = source; r = conditions; self.any = any }

        /// Nil when the condition does not hold, or when that can't be told now.
        mutating func look(_ c: WaitCondition, _ i: Int) async throws -> WaitFound? {
            let gone = c.gone == true
            switch c.kind {
            case .event, .connection, .lookup, .still, .command: return nil
            case .text:
                // Every text that is waited for in this place, for it is read once. That something is gone only all of it can tell.
                let here = r.filter { $0.kind == .text && $0.region == c.region }, words = here.filter { $0.gone != true }.compactMap(\.text), whole = words.count < here.count, any = any
                let enough = { @Sendable (found: [RecognizedText]) in
                    func there(_ w: String) -> Bool { found.contains { Waiter.has($0.text, w) } }
                    return any ? words.contains(where: there) : !whole && words.allSatisfy(there)
                }
                if texts[c.region] == nil {
                    do { texts[c.region] = try await source.texts(in: c.region, enough: enough); read.insert(c.region) } catch let e as ViyError { unread[c.region] = e }
                }
                guard let all = texts[c.region] else { return nil }
                // Reading may have ended there, and the wait ends with the one that was found.
                if gone, any, enough(all) { return nil }
                let t = all.first { Waiter.has($0.text, c.text!) }
                return gone ? (t == nil ? WaitFound(condition: i) : nil) : t.map { WaitFound(condition: i, text: $0.text, frame: $0.frame) }
            case .window:
                let s = await state()
                if c.title != nil || c.id != nil, s.accessibility == false { throw Self.noTitles }
                if c.id != nil { try s.guest["session"]?.needIdentifiers() }
                guard let windows = s.windows else { return nil }
                let w = windows.first { (c.app == nil || Waiter.same($0.app, c.app!)) && (c.title == nil || Waiter.has($0.title, c.title!)) && (c.id == nil || $0.identifier == c.id) }
                return gone ? (w == nil ? WaitFound(condition: i) : nil) : w.map { WaitFound(condition: i, window: $0) }
            case .app:
                let s = await state()
                guard let apps = s.apps else { return nil }
                let a = apps.first { Waiter.same($0, c.app!) && (c.active != true || $0.pid == s.activeApp?.pid) }
                return gone ? (a == nil ? WaitFound(condition: i) : nil) : a.map { WaitFound(condition: i, app: $0) }
            case .element:
                let ids = r.contains { $0.id != nil }, key = (c.scope ?? .front).rawValue
                if lists[key] == nil {
                    do { lists[key] = .some(try await source.elements(ElementsRequest(scope: c.scope, identified: ids ? true : nil, limit: 2000, seconds: 3))) }
                    catch let e as ViyError where e.code == .accessibilityNotGranted || e.code == .badRequest { throw e } catch { lists[key] = .some(nil) }
                }
                guard let list = lists[key] ?? nil else { return nil }
                // The same as a click finds, so that what was waited for can be clicked, and the text of a label counts.
                let tree = ElementTree(list.all), e = c.target.matches(in: tree).first.map { tree.elements[$0] }
                // An incomplete list can't prove that something is gone.
                if gone { return e == nil && !(c.row.map(tree.inRows) ?? tree.elements).contains(where: { Self.mayBe($0, c) }) && list.truncated.isEmpty && list.unresponsive.isEmpty ? WaitFound(condition: i) : nil }
                return e.map { WaitFound(condition: i, element: $0) }
            }
        }

        /// For `gone`: a click leaves out windows and menus with this name, and what did not tell its place, but they are still there.
        private static func mayBe(_ e: ElementInfo, _ c: WaitCondition) -> Bool {
            if let f = e.frame, f.width <= 0 || f.height <= 0 { return false }
            return (c.role == nil || [e.role, e.subrole].contains { $0?.compare(c.role!, options: .caseInsensitive) == .orderedSame })
                && (c.name == nil || Waiter.has(e.name, c.name!) || Waiter.has(e.label, c.name!)) && (c.value == nil || Waiter.has(Waiter.text(e.value), c.value!)) && (c.id == nil || e.identifier == c.id)
        }

        private mutating func state() async -> VMStatus {
            if let status { return status }
            let s = await source.status(brief: false); status = s; return s
        }

        private static let noTitles = ViyError(.accessibilityNotGranted, "Titles of windows need the Accessibility permission of ViyGuestTools in the VM.", hint: "Wait for the window by app only, or for a text on the screen.")
    }
}

extension VMHost: WaitSource {
    func canCome() throws { try Paused.refuse("vm.wait_for", state) }
    var networkCursor: String? { network?.cursor }
    func network(_ c: WaitCondition, since: String) throws -> WaitFound? { try network?.find(c, since: since) }

    func glance() async -> (cells: [UInt8], columns: Int)? {
        let columns = width / Stillness.cell
        return await smallPicture(columns, height / Stillness.cell).map { ($0, columns) }
    }

    func command(_ r: CommandRequest) async throws -> CommandState {
        try CommandMethods.needBackground(guest.parts[.root]?.hello)
        // Cleaned here, because errors tell a still shorter end of it.
        return try await redactor.clean(guest.call(.root, "exec.look", JSONValue(encoding: r), timeout: 5)).decode()
    }

    func canPaste() throws {
        guard let hello = guest.parts[.session]?.hello else { throw GuestConnection.gone }
        guard !hello.capabilities.contains(.pasteboard) else { return }
        throw ViyError(.toolsOutdated, "The guest tools of this VM (\(hello.version)) can't paste.", hint: "Update them: viy tools update <vm>")
    }
    func lend(_ text: String) async throws { _ = try await guest.call(.session, "pasteboard.put", JSONValue(encoding: PasteRequest(text: text)), timeout: 10) }
    func takeBack(within: Double) async throws -> PasteResult { try await guest.call(.session, "pasteboard.restore", JSONValue(encoding: PasteEnd(within: within)), timeout: within + 10).decode() }

    func resolve(_ path: String) async throws -> PanelPlace {
        let r: ExecResult = try await guest.call(.root, "exec.run", JSONValue(encoding: ExecRequest(command: ["/bin/zsh", "-fc", PanelPlace.script, "zsh", path], timeout: 10)), timeout: 18).decode()
        guard r.status == 0, let p = PanelPlace(printed: r.output) else { throw ViyError(.internalError, "The VM did not tell where \(path) leads: \(r.errors.prefix(200))") }
        return p
    }

    func shown(_ e: ElementInfo) -> ElementInfo { redactor.clean(e) }

    func act(_ r: ElementActionRequest) async throws { try mustAct(); _ = try await guest.call(.session, "element.act", JSONValue(encoding: r), timeout: 10) }

    func elements(_ r: ElementsRequest) async throws -> ElementList {
        if r.app != nil || r.identified == true { try guest.parts[.session].map { try GuestPart($0.hello).needIdentifiers() } }
        // The first read of a browser builds its tree before the time of the read itself begins.
        let list: ElementList = try await guest.call(.session, "elements.get", JSONValue(encoding: r), timeout: min(30, max(0, r.seconds ?? 5)) + 10).decode()
        // Older guest tools don't tell labels.
        return list.labelled()
    }

    func texts(in region: Rect?, enough: @escaping @Sendable ([RecognizedText]) -> Bool) async throws -> [RecognizedText] {
        let part = try ScreenshotLayout(.init(region: region), screenWidth: width, screenHeight: height).region
        let frame = try await fullFrame()
        guard let image = frame.cropping(to: part) else { return [] }
        return try await offMain { try TextRecognizer.shared.readClosely(image, enough: enough) }.map { t in
            var t = t; t.frame.x += part.minX; t.frame.y += part.minY; return t
        }
    }
}

/// Runs something that blocks on a thread of its own, so that it never holds one of the few shared ones.
func offMain<T: Sendable>(_ job: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { c in Thread.detachNewThread { c.resume(with: Result { try job() }) } }
}
