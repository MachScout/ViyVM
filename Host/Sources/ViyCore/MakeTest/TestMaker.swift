import Foundation
import ViyProtocol

/// Makes the steps of a test from what one client did in a VM. What it only looked at, what failed and how long it paused is left out;
/// what it waited for is kept as an expectation.
public struct TestMaker {
    public private(set) var draft: TestDraft
    /// For who asked for the test, and not for the file.
    public private(set) var remarks: [String] = []

    /// An element with what was known of it when it was used.
    private struct Seen { var place: TestPlace; var app: TestApp?; var filled = false; var note: String? }

    /// Commands that are among the expectations: the agent tried them, and they are no steps.
    private let checks: Set<String>
    /// Seconds that the client let pass since the last step.
    private var paused = 0.0
    private var scrolled = false
    /// The field or window that has the keyboard, as far as the steps tell.
    private var focus: TestPlace?
    /// Applications by the refs of their elements, from the lists that the client read.
    private var listed: [String: (app: TestApp, element: ElementInfo)] = [:]
    /// The last action, to see whether the same comes once more, and the request it came in.
    private var last: (action: InputAction, request: Int)?, request = 0
    private var failed = 0, others: [String: Int] = [:], looks: [String] = [], unknown: Set<String> = [], comparedSystem = false

    /// Of the entries only those of `client` count; the beginning of its name is enough. The others are told about.
    public init(_ head: JournalHead, _ entries: [JournalEntry], client: String, name: String, expect: [TestStep] = [], commands: [String] = []) {
        draft = TestDraft(name: name, vm: head.vm, os: head.os, client: client, made: head.began, image: head.image)
        checks = Set(commands)
        for e in entries where e.params?[ExpectationCheck.mark] == nil {
            request += 1
            if e.client == "person" { if e.action == "control.taken" || Self.does(e) { person() }; continue }
            guard e.client.hasPrefix(client) else { if e.client != "viy", Self.does(e) { others[e.client, default: 0] += 1 }; continue }
            take(e)
        }
        tidy()
        var proof = expect.map { s in
            guard case .expect(.element(let p, let state))? = s.act, p.root == .screen, p.window == nil else { return s }
            var s = s; s.act = .expect(.element(whole(p), state)); return s
        }
        // What the client waited for last is often the proof itself. It is written once, with the time that it had.
        while let last = draft.steps.last, last.note == nil, case .expect? = last.act, let same = proof.firstIndex(where: { $0.act == last.act }) {
            proof[same].within = [proof[same].within, last.within].compactMap { $0 }.max(); draft.steps.removeLast()
        }
        draft.steps += proof
        if expect.contains(where: { if case .expect(.connection) = $0.act { true } else if case .expect(.lookup) = $0.act { true } else { false } }) { draft.network = true }
        remark()
    }

    /// Who worked in a VM: the last agent, or else the command line.
    public static func client(in entries: [JournalEntry]) -> String? {
        entries.last { $0.client.hasPrefix("mcp") && does($0) }?.client ?? (entries.contains { $0.client.hasPrefix("cli") && does($0) } ? "cli" : nil)
    }

    private static func does(_ e: JournalEntry) -> Bool {
        ["vm.input", "vm.element_action", "vm.type_credential", "vm.exec", "vm.exec_start", "vm.exec_secret", "vm.exec_root", "vm.permission", "vm.net_set", "vm.conditions_set"].contains(e.action) || e.action == "vm.copy" && e.params?["direction"]?.string == "to_vm"
    }

    /// For an element that is not there any more, or that nobody could look for: where it was when it was used, or else in the application used last.
    private func whole(_ p: TestPlace) -> TestPlace {
        if let known = known(ElementTarget(role: p.role, name: p.name, id: p.id, row: p.row)) { return known }
        guard p.role != "MenuItem", let app = draft.steps.last(where: { $0.act?.places.last?.app != nil })?.act?.places.last?.app else { return p }
        var p = p; p.root = .app(app); return p
    }

    /// It was used before, and then the runner saw where it is.
    private func known(_ t: ElementTarget) -> TestPlace? {
        draft.steps.lazy.flatMap { $0.act?.places ?? [] }.last { p in
            p.role == (t.role ?? p.role) && (t.id != nil || t.name != nil) && (t.id == nil || p.id == t.id) && (t.name == nil || ElementTarget.has(p.name, t.name!)) && t.row == p.row
        }
    }

    // MARK: Requests

    private mutating func take(_ e: JournalEntry) {
        let p = e.params ?? .object([:])
        if e.error != nil, e.action != "vm.input" { if Self.does(e) { failed += 1 }; return }
        let hits = e.hits ?? []
        func hit(_ n: Int, to: Bool? = nil) -> JournalHit? { hits.first { $0.action == n && $0.to == to } }
        switch e.action {
        case "vm.input": input(e, p, hit)
        case "vm.element_action": if let r: ElementActionRequest = try? p.decode() { act(r, seen(hit(1), ref: r.ref)) }
        case "vm.type_credential":
            guard let r: TypeCredentialRequest = try? p.decode() else { return }
            guard e.result?["outcome"]?.string != "interrupted" else { failed += 1; return }
            credential(r, hit(1).map(seen))
        case "vm.wait_for": if let r: WaitRequest = try? p.decode() { waited(r, e, hit) }
        case "vm.exec", "vm.exec_root", "vm.exec_start": if let r: ExecRequest = try? p.decode() { run(r, e) }
        case "vm.exec_secret": add(nil, note: "A build of an Xcode project ran here: \(((try? p.decode()) as ExecRequest?)?.command?.joined(separator: " ") ?? "?"). Its arguments and variables were not written down.")
        case "vm.exec_look": if p["stop"]?.bool == true { add(nil, note: "The agent ended here the command that it had started in the background.") }
        case "vm.copy": if let r: CopyRequest = try? p.decode() { copy(r) }
        case "vm.permission": if let r: PermissionRequest = try? p.decode() { add(.permission(r.permission, app: r.app, on: r.revoke != true)); focus = nil }
        case "vm.net_set": if let c: NetworkChange = try? p.decode() { draft.network = true; add(.network(c)) }
        case "vm.conditions_set": if let c: ConditionChange = try? p.decode() { conditions(c, try? Self.whole(e.result).decode()) }
        case "vm.elements":
            // What is read alone does not say whose it is; the list before does.
            guard let list: ElementList = try? Self.whole(e.result).decode() else { return }
            for part in [list] + (list.floating ?? []) {
                guard let app = part.window?.app ?? part.app else { continue }
                for x in part.elements { listed[x.ref] = (TestApp(id: app.bundleID, name: app.name), x) }
            }
        case "vm.record_start", "vm.net_capture_start", "vm.stop", "vm.pause", "vm.resume", "vm.request_accessibility", "vm.update_tools", "vm.apply_settings": break
        case let other where other.hasPrefix("vm.system_"): comparedSystem = true
        case let other: if !Sorting.looks.contains(other) { unknown.insert(other) }
        }
    }

    private mutating func conditions(_ c: ConditionChange, _ out: ConditionResult?) {
        // Asked for afterwards, when Finder still had the old language: in a test that belongs to the language.
        if c == ConditionChange(restart: true), let n = draft.steps.lastIndex(where: { if case .conditions(let l)? = $0.act { l.language != nil || l.region != nil } else { false } }), case .conditions(var l)? = draft.steps[n].act {
            l.restart = true; draft.steps[n].act = .conditions(l); return
        }
        let failed = out?.failed.map(\.name.words) ?? []
        add(.conditions(c), note: failed.isEmpty ? nil : "macOS did not take this: \(failed.joined(separator: ", ")). A test fails there.")
        focus = nil
    }

    /// Lists in a journal are cut, and a text stands where the rest was.
    private static func whole(_ v: JSONValue?) -> JSONValue {
        switch v {
        case .array(let a)?: .array(a.filter { if case .string(let s) = $0, s.hasPrefix("… (") { false } else { true } }.map(whole))
        case .object(let o)?: .object(o.mapValues(whole))
        default: v ?? .null
        }
    }

    private mutating func person() {
        let note = "A person worked in the VM here. The journal does not know what they did."
        if draft.steps.last?.note != note { draft.steps.append(TestStep(nil, note: note)) }
        focus = nil
    }

    // MARK: Mouse and keyboard

    private mutating func input(_ e: JournalEntry, _ p: JSONValue, _ hit: (Int, Bool?) -> JournalHit?) {
        struct Input: Decodable { var actions: [InputAction] }
        guard let all: Input = try? Self.whole(p).decode() else { return }
        let result: InputResult? = try? Self.whole(e.result).decode()
        if e.error != nil { failed += 1 }
        for (i, a) in all.actions.prefix(e.error == nil ? all.actions.count : e.done ?? 0).enumerated() {
            let n = i + 1, step = result?.steps?.first { $0.action == n }, there = hit(n, nil).map(seen)
            switch a {
            case .click(let x, let y, let button, let count, let modifiers): click(a, there, button, count, modifiers, at: (x, y), 0)
            case .clickElement(let t, let button, let count, let modifiers, _): click(a, there ?? seen(t, step?.element), button, count, modifiers, at: nil, step?.seconds ?? 0)
            case .moveTo(let t, _):
                // Only a menu opens by it; everything else is a way of the mouse.
                let s = there ?? seen(t, step?.element)
                if s.place.role == "MenuItem" { add(.click(s.place, .left), note: s.note) }
            case .move: break
            case .scroll: scrolled = true
            case .drag(let x, let y, let toX, let toY):
                if let from = there, let to = hit(n, true).map(seen) { add(.drag(from.place, to: to.place), note: from.note ?? to.note) } else {
                    add(nil, note: "The agent dragged from \(Int(x)), \(Int(y)) to \(Int(toX)), \(Int(toY)), where no elements were found. A test can only drag an element onto another.")
                }
                focus = nil
            case .key(let k): keys(k, there, first: n == 1)
            case .type(let t), .secret(let t, _): enter(t, there, paste: false)
            case .paste(let t): enter(t, there, paste: true)
            case .chooseFile(let path, _): add(.chooseFile(path), note: Changing.has(path) ? Changing.note : nil); focus = nil
            case .wait(let ms): paused += Double(ms) / 1000
            case .waitFor(let c, _): wait(c, step?.found, there, step?.seconds ?? 0)
            }
            last = (a, request)
        }
    }

    private mutating func click(_ a: InputAction, _ s: Seen?, _ button: InputAction.Button, _ count: Int, _ modifiers: [String], at p: (x: Double, y: Double)?, _ seconds: Double) {
        guard let s else {
            let p = p ?? (0, 0)
            if button == .left, count == 1, modifiers.isEmpty {
                add(.clickAt(x: p.x, y: p.y), note: "No element was found at this place. A click by coordinates misses as soon as something moves" + (scrolled ? ", and the agent had scrolled before it." : "."))
            } else { add(nil, note: "The agent clicked otherwise than once with the left button at \(Int(p.x)), \(Int(p.y)), where no element was found. A test can do that only with an element.") }
            focus = nil
            return
        }
        var note = s.note
        if !modifiers.isEmpty { note = "The agent held \(modifiers.joined(separator: "+")) during this click. The library can't do that." }
        // Twice in one request is meant; in two it may be a second try.
        if let last, last.action == a, last.request != request, case .click(s.place, _)? = draft.steps.last?.act, s.place.role != "MenuItem" { note = "The agent clicked this twice, one request after the other. If the first click was only lost, leave one out." }
        add(.click(s.place, button == .right ? .right : count == 2 ? .double : .left), note: note, seconds)
        // Three clicks select the line, for what is typed next.
        if count == 3, s.place.isField { add(.keys(["cmd+a"])) }
        focus = s.place
        filled = s.filled
    }
    /// Whether the field with the focus had a text when it was clicked.
    private var filled = false

    /// Keys without a field go to whatever has the focus, and a test is faster than an agent: it waits until that is there.
    private mutating func keys(_ k: String, _ s: Seen?, first: Bool) {
        if first, let s { settle(s) }
        let note = k.lowercased() == "cmd+v" && !draft.steps.contains { if case .keys(let all) = $0.act { !Set(all).isDisjoint(with: ["cmd+c", "cmd+x"]) } else { false } } ? "This pastes what was on the pasteboard of that run. Better give the text: paste(\"…\")." : nil
        if note == nil, !first, case .keys(let all)? = draft.steps.last?.act, draft.steps.last?.note == nil { draft.steps[draft.steps.count - 1].act = .keys(all + [k]) } else { add(.keys([k]), note: note) }
        // Others move the focus, or open something that takes it.
        if !["cmd+a", "cmd+c", "delete", "left", "right", "up", "down", "home", "end", "cmd+left", "cmd+right", "cmd+up", "cmd+down"].contains(k.lowercased()) { focus = nil }
    }

    /// Waits for the element or the window that had the focus, unless the last steps were there already.
    private mutating func settle(_ s: Seen) {
        guard s.place != focus, !draft.steps.isEmpty else { return }
        if !s.place.isField || s.note != nil {
            guard let w = s.place.window, w.id != nil || w.title.map({ !Changing.has($0) }) == true else { return }
            let window = TestPlace(s.place.root, window: w, role: "Window")
            guard draft.steps.last(where: { $0.act?.places.isEmpty == false })?.act?.places.last?.window != w else { return }
            add(.expect(.element(window, .exists)), onlyWaits: true)
        } else { add(.expect(.element(s.place, .focused)), onlyWaits: true); focus = s.place }
    }

    private mutating func enter(_ text: String, _ s: Seen?, paste: Bool) {
        var text = text, note = Changing.has(text) ? Changing.note : nil
        if let cut = text.firstMatch(of: /… \(\d+ more characters\)$/) { text.removeSubrange(cut.range); note = "The journal keeps only the beginning of this text. Put the whole one here." }
        if let mark = text.wholeMatch(of: /‹(.+)\.([^.‹›]+)›/) { return credential(TypeCredentialRequest(account: String(mark.1), field: String(mark.2)), s) }
        if text.contains("‹") { note = "A value of an account stood in this text, and its name stands there now." }

        // With the focus known from a click, that counts: right after it the guest may not tell the new focus yet.
        var field = focus?.isField == true ? focus : nil, replaces = false, clicked = false
        if let field, case .click(field, _)? = draft.steps.last?.act { clicked = true; replaces = !filled }
        if !clicked, let s, s.place.isField { if s.place != field { field = s.place; filled = s.filled } }
        if case .keys(let all)? = draft.steps.last?.act, all.last?.lowercased() == "cmd+a", field != nil {
            replaces = true
            if all.count > 1 { draft.steps[draft.steps.count - 1].act = .keys(all.dropLast()) } else { draft.steps.removeLast() }
            if let field, case .click(field, _)? = draft.steps.last?.act { clicked = true }
        } else if !clicked, let field {
            // Whoever gets the focus with Tab, or in a panel that opens, has all of its text selected. A text area keeps its cursor.
            let fresh = !draft.steps.contains { if case .enter(_, field, _)? = $0.act { true } else { false } }
            replaces = !filled || field.role != "TextArea" && fresh && focus != field
        }
        if field?.role == "SecureTextField" { text = "password"; note = "The agent typed a password as plain text. Keep it among the accounts and use typeCredential." }
        // Return is a key of its own: it does something else than the text.
        let returns = !paste && field?.role != "TextArea" && text.hasSuffix("\n") && !text.dropLast().contains("\n") && text.count > 1
        if returns { text.removeLast() }

        if replaces, let field {
            let click = clicked ? draft.steps.removeLast() : nil
            // Typed anew at once: only the last text counts.
            if case .enter(_, field, _)? = draft.steps.last?.act { draft.steps.removeLast() }
            add(.enter(text, into: field, paste: paste), note: note ?? click?.note ?? s?.note, within: click?.within)
            focus = field; filled = true
        } else {
            if !clicked, let s { settle(s) }
            add(.enter(text, into: nil, paste: paste), note: note)
        }
        if returns { add(.keys(["return"])); focus = nil }
    }

    private mutating func credential(_ r: TypeCredentialRequest, _ s: Seen?) {
        var field = s.flatMap { $0.place.isField ? $0.place : nil }
        var click: TestStep?
        if let f = focus, f.isField, case .click(f, _)? = draft.steps.last?.act { field = f; click = draft.steps.removeLast() }
        add(.credential(account: r.account, field: r.field, into: field, submit: r.submit == true), note: field == nil ? nil : click?.note ?? s?.note, within: click?.within)
        focus = r.submit == true ? nil : field
    }

    private mutating func act(_ r: ElementActionRequest, _ s: Seen?) {
        if r.action == .scrollToVisible { return }
        guard var s else { return add(nil, note: "The agent did \(r.action.rawValue) with an element that the journal does not know.") }
        switch r.action {
        case .press:
            // A closed menu is not on the screen, but its items can be pressed.
            if s.place.role == "MenuItem", s.place.window == nil, let app = s.app { s.place.root = .menuBar(app) }
            add(.press(s.place), note: s.note)
            focus = nil
        case .setValue:
            let text = r.value?.string
            add(.set(s.place, r.value ?? .string("")), note: text.map(Changing.has) == true ? Changing.note : s.note)
        case .focus: add(.click(s.place, .left), note: s.note); focus = s.place; filled = s.filled
        case .showMenu: add(.click(s.place, .right), note: s.note); focus = nil
        case .scrollToVisible: break
        }
    }

    // MARK: Waits

    private mutating func waited(_ r: WaitRequest, _ e: JournalEntry, _ hit: (Int, Bool?) -> JournalHit?) {
        guard let out: WaitResult = try? Self.whole(e.result).decode(), out.satisfied else { return }
        for f in out.found where r.conditions.indices.contains(f.condition) { wait(r.conditions[f.condition], f, hit(f.condition + 1, nil).map(seen), out.seconds) }
    }

    private mutating func wait(_ c: WaitCondition, _ f: WaitFound?, _ s: Seen?, _ seconds: Double) {
        let gone = c.gone == true
        var note: String?
        let check: TestCheck
        switch c.kind {
        case .still: paused += seconds; return
        case .command: return command(c, f, seconds)
        case .window: check = .window(app: c.app, title: c.title, id: c.id, gone: gone); note = c.title.map(Changing.has) == true ? Changing.note : nil
        case .app: check = .app(c.app ?? "", gone ? .gone : c.active == true ? .active : .running)
        case .text: check = .text(c.text ?? "", in: c.region, gone: gone); note = c.text.map(Changing.has) == true ? Changing.note : nil
        case .event: guard let type = c.event else { return }; check = .event(type, app: c.app, title: c.title)
        case .connection: check = .connection(c.host ?? ""); draft.network = true
        case .lookup: check = .lookup(c.host ?? ""); draft.network = true
        case .element:
            let t = ElementTarget(role: c.role, name: c.name, value: c.value, id: c.id, row: c.row, scope: c.scope)
            let seen = s ?? self.seen(t, f?.element)
            note = seen.note
            let now = f?.element?.value
            let state: TestCheck.State = if gone { .gone } else if let v = c.value {
                // The text of a label is its name too.
                seen.place.role == "StaticText" && seen.place.name != nil ? .exists : now?.string == nil && now != nil ? .value(now!) : now?.string == v ? .value(.string(v)) : .containing(v)
            } else { .exists }
            check = .element(seen.place, state)
            if note == nil, let v = c.value, Changing.has(v) { note = Changing.note }
        }
        add(.expect(check), note: note, seconds)
    }

    /// The end of a command, or a text in its output.
    private mutating func command(_ c: WaitCondition, _ f: WaitFound?, _ seconds: Double) {
        guard let id = c.id, let n = draft.steps.lastIndex(where: { if case .start(_, id, _, _)? = $0.act { true } else { false } }), case .start(let what, _, _, let asRoot)? = draft.steps[n].act else { return }
        if let text = c.text { return add(.expect(.wrote(id, text)), note: nil, seconds) }
        let took = f?.command?.seconds ?? seconds
        // Nothing was done meanwhile, so it did not have to run in the background.
        if n == draft.steps.count - 1 { draft.steps[n].act = .run(what, asRoot: asRoot); draft.steps[n].within = Self.patience(took, over: 30) } else {
            draft.steps[n].act = .start(what, id: id, tellsEnd: true, asRoot: asRoot)
            add(.expect(.ended(id)), note: nil, took)
        }
    }

    // MARK: Commands and files

    private mutating func run(_ r: ExecRequest, _ e: JournalEntry) {
        let line = r.shell ?? r.command?.map(ShellLine.quoted).joined(separator: " ") ?? "", asRoot = r.root == true
        if checks.contains(line) || DebugRun.isEnding(line) { return }
        if r.background == true {
            guard let id = e.result?["id"]?.string else { return }
            return add(.start(r.command.map(GuestCommand.program) ?? .line(line), id: id, tellsEnd: false, asRoot: asRoot), note: note(line))
        }
        if e.result?["status"]?.int != 0 { failed += 1; return }
        if let words = r.command {
            if let app = ShellLine.launch(words) { return launch(app) }
            if let s = ShellLine.sleep(words) { paused += s; return }
            if ShellLine.looks(line) { looks.append(line); return }
            add(.run(.program(words), asRoot: asRoot), note: note(line))
        } else {
            var parts = ShellLine.parts(line) ?? [line], rest = line
            func sleep(_ p: String?) -> Double? { p.flatMap(ShellLine.words).flatMap(ShellLine.sleep) }
            // A pause or a look at the end was for the agent; one between two commands may be there for the second.
            while let s = sleep(parts.first) { paused += s; rest = ShellLine.without(first: parts.removeFirst(), rest) }
            while let p = parts.last, sleep(p) != nil || ShellLine.looks(p) { paused += sleep(p) ?? 0; rest = ShellLine.without(last: parts.removeLast(), rest) }
            if parts.isEmpty { if !ShellLine.parts(line)!.allSatisfy({ sleep($0) != nil }) { looks.append(line) }; return }
            if parts.count == 1, let app = ShellLine.words(parts[0]).flatMap(ShellLine.launch) { return launch(app) }
            add(.run(.line(rest), asRoot: asRoot), note: note(line))
        }
        draft.steps[draft.steps.count - 1].within = Self.patience(e.seconds, over: 30)
    }
    private func note(_ line: String) -> String? {
        line.contains("‹") ? "A value of an account stood in this command, and its name stands there now." : line.contains(/… \(\d+ more characters\)$/) ? "The journal keeps only the beginning of this line. Put the whole one here." : Changing.has(line) ? Changing.note : nil
    }

    private mutating func launch(_ app: String) {
        if case .launch(app)? = draft.steps.last?.act { return }
        add(.launch(app)); focus = nil
    }

    private mutating func copy(_ r: CopyRequest) {
        guard r.direction == .toVM else { looks.append("copy \(r.vmPath) from the VM"); return }
        let host = r.hostPath.hasSuffix("/") ? String(r.hostPath.dropLast()) : r.hostPath, name = URL(filePath: host).lastPathComponent
        if name.hasSuffix(".app"), ["/Applications", "/Applications/", "/Applications/\(name)", "/Applications/\(name)/"].contains(r.vmPath) { return add(.install(host)) }
        add(.copy(from: host, to: r.vmPath, replace: r.replace == true), note: Changing.has(r.hostPath) ? "The file of that run. Is it still there under this name?" : nil)
    }

    // MARK: Elements

    private func seen(_ h: JournalHit) -> Seen {
        let p = TestPlace(h)
        var note: String?
        if [p.id, p.name, p.row, p.window?.title, p.window?.text].contains(where: { $0.map(Changing.has) == true }) { note = Changing.note } else if h.way == .place {
            note = "Only its place tells this one from others like it. Give it an accessibilityIdentifier, or name its row."
        } else if h.partly == true { note = "Not everything on the screen could be read, so others may fit too." }
        return Seen(place: p, app: h.app == nil && h.appName == nil ? nil : TestApp(id: h.app, name: h.appName), filled: h.filled == true, note: note)
    }

    /// When the runner did not see it, what the list said before.
    private func seen(_ h: JournalHit?, ref: String) -> Seen? {
        if var h, h.app == nil, let l = listed[ref] { h.app = l.app.id; h.appName = l.app.name; return seen(h) }
        if let h { return seen(h) }
        return listed[ref].map { l in seen(ElementTarget(role: l.element.role, name: l.element.name ?? l.element.label, id: l.element.identifier), l.element, l.app) }
    }

    /// Without a look of the runner: by what the client said and what was found.
    private func seen(_ t: ElementTarget, _ e: ElementInfo?, _ app: TestApp? = nil) -> Seen {
        if let ref = t.ref, let s = listed[ref], app == nil { return seen(ElementTarget(role: s.element.role, name: s.element.name ?? s.element.label, id: s.element.identifier), s.element, s.app) }
        var t = t
        t.role = e?.role ?? t.role.map(Self.role)
        if let name = e?.name ?? e?.label ?? (t.role == "StaticText" ? e?.value?.string ?? t.name ?? t.value : nil), !name.isEmpty { t.name = name }
        if t.ref == nil, let known = known(t) { return Seen(place: known, app: known.app) }
        var p = TestPlace(t, app: app ?? (t.role == "MenuItem" ? nil : draft.steps.last { $0.act?.places.last?.app != nil }?.act?.places.last?.app))
        if e != nil { p.part = false }
        return Seen(place: p, note: e == nil && t.name == nil && t.id == nil && t.row == nil ? "Nobody saw which element this was." : nil)
    }

    /// Clients may write a role in any case, the library takes it as it is.
    private static func role(_ s: String) -> String {
        let s = s.hasPrefix("AX") ? String(s.dropFirst(2)) : s
        return ["Button", "CheckBox", "RadioButton", "PopUpButton", "MenuButton", "MenuItem", "MenuBarItem", "TextField", "SecureTextField", "TextArea", "ComboBox", "StaticText", "Link", "Image", "Slider", "Group", "Row", "Cell", "Table", "Outline", "List", "Window", "Sheet", "ScrollArea", "WebArea", "DisclosureTriangle", "TabGroup", "Toolbar"].first { $0.lowercased() == s.lowercased() } ?? s
    }

    // MARK: The list

    private mutating func add(_ act: TestAct?, note: String? = nil, _ seconds: Double = 0, onlyWaits: Bool = false, within: Double? = nil) {
        // Pauses are not repeated, but where the client gave the application much time the test has to have it too.
        let waits = act?.waits == true
        draft.steps.append(TestStep(act, note: note, onlyWaits: onlyWaits, within: waits ? [Self.patience(seconds + paused, over: 10), within].compactMap { $0 }.max() : nil))
        if waits { paused = 0 }
        if act != nil { scrolled = false }
    }

    /// Three times what it took, in tens of seconds; nil when that is not more than `limit`.
    static func patience(_ took: Double, over limit: Double) -> Double? { let s = (took * 3 / 10).rounded(.up) * 10; return s > limit ? min(s, 600) : nil }

    /// Takes out waits that say nothing more than the step after them.
    private mutating func tidy() {
        for i in draft.steps.indices.dropLast().reversed() where draft.steps[i].note == nil {
            guard case .expect(let check)? = draft.steps[i].act, let next = draft.steps[i + 1].act else { continue }
            let place = next.places.first
            let same: Bool = switch check {
            case .element(let p, .exists): p == place || p.role == "Window" && place?.window != nil && p.window == place?.window
            case .element(let p, .focused): p == place
            case .window(let app, let title, let id, false): place?.window.map { w in (id == nil || w.id == id) && (title == nil || ElementTarget.has(w.title, title!)) && (app == nil || place?.app?.isCalled(app!) == true) } ?? false
            default: false
            }
            if same {
                draft.steps[i + 1].within = [draft.steps[i].within, draft.steps[i + 1].within].compactMap { $0 }.max()
                draft.steps.remove(at: i)
            }
        }
        // `launch` waits for these by itself.
        for i in draft.steps.indices.dropFirst().reversed() {
            if case .launch(let app)? = draft.steps[i - 1].act, case .expect(.app(let said, let state))? = draft.steps[i].act, state != .gone, TestApp(id: app, name: nil).isCalled(said) || TestApp(id: nil, name: said).isCalled(app) { draft.steps.remove(at: i) }
        }
    }

    private mutating func remark() {
        func several(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(many)" }
        if draft.steps.isEmpty { remarks.append("Nothing was done that a test could repeat.") } else if draft.expectations == 0 { remarks.append("The test checks nothing yet: say with expect what has to be so at the end.") }
        let notes = draft.steps.count { $0.note != nil }
        if notes > 0 { remarks.append("\(several(notes, "step has", "steps have")) a comment that says why a person has to look there.") }
        if !looks.isEmpty { remarks.append("Left out as looks: \(looks.prefix(5).map { "\($0.split(separator: "\n").first ?? "")" }.joined(separator: " · "))\(looks.count > 5 ? " and \(looks.count - 5) more" : ""). If one of them was the proof, name it in expect.") }
        if failed > 0 { remarks.append("Left out: \(several(failed, "request that failed", "requests that failed")).") }
        if !unknown.isEmpty { remarks.append("Left out, because no step of a test does it: \(unknown.sorted().joined(separator: ", ")).") }
        if comparedSystem { remarks.append("What changed in the system is not in the test. If that was the proof, add it by hand: vm.markSystem(), and at the end expectSystem or expectNothingLeft.") }
        if !others.isEmpty { remarks.append("Not in the test is what others did in this VM: \(others.sorted { $0.key < $1.key }.prefix(5).map { "\($0.key) (\($0.value))" }.joined(separator: ", ")).") }
        if draft.image == nil { remarks.append("It is not known which image the VM was made from.") }
    }
}

extension TestAct {
    /// The elements it is about.
    var places: [TestPlace] {
        switch self {
        case .click(let p, _), .press(let p), .set(let p, _), .enter(_, let p?, _), .credential(_, _, let p?, _), .expect(.element(let p, _)): [p]
        case .drag(let a, let b): [a, b]
        default: []
        }
    }
    /// The library gives it a time, and more can be asked for.
    var waits: Bool {
        switch self {
        case .chooseFile: true
        case .expect(.event), .expect(.connection), .expect(.lookup): true
        case .expect: true
        default: !places.isEmpty
        }
    }
}
