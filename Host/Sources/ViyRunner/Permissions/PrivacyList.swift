import Foundation
import ViyCore
import ViyProtocol

/// Full Disk Access and Accessibility: a list of applications in Privacy & Security.
@MainActor struct PrivacyList {
    let run: SettingsRun, permission: PermissionKind, app: PermissionSubject
    private var list: SettingsGuide.List { run.guide.list(permission) }
    private var on: Bool { run.on }

    func change() async throws -> (granted: Bool, state: String) {
        let build = on ? try await requirement() : nil
        var renewed = false, known = false, given = false
        // The switch shows what is wanted before macOS agrees to it, so only a window opened anew tells the truth.
        for _ in 1...4 {
            try await open()
            let there = try await row()
            if on, let there, !renewed, !given, there ? try await isOld(build) : !app.isExtension {
                renewed = true
                if !known { try await run.desk.checkPassword(); known = true }
                // Of an older build, or only made by macOS when an application tried. Which one that was the list does not tell, only a name;
                // so what is given is a new entry, by the path of the application. For an extension only macOS can make one: the panel of
                // System Settings does not open what lies inside of an application.
                run.did("remove the entry that was there")
                guard try await reset() else { throw run.failed("The entry of an older build of \(app.name) could not be removed, so the switch says nothing about this build.", hint: "Remove \(app.name) from the list with the button \"Remove\", then call this again.") }
                continue
            }
            if on, there != nil, renewed, !given { throw run.failed("The entry of \(app.name) was removed, and one of that name is still there: another application has the same name, or macOS kept it. Nothing was switched on.", hint: "Quit \(app.name): it may have asked again. If there is another application of that name, remove or rename it. Then call this again.") }
            // The list may call it something else. Without an entry this does nothing, with one it takes it away.
            if !on, there == nil, try await !reset() { throw run.failed("The list has no \(app.name), and macOS could not tell whether \(app.id) has the permission.") }
            if (there == true) == on {
                if on, let build { try await remember(build) }
                try await run.close()
                return (on, there == nil ? "not in the list" : list.kind == .details ? "in the list" : on ? "switched on" : "switched off")
            }
            // Told now, and not when macOS asks for it.
            if !known { try await run.desk.checkPassword(); known = true }
            if there == nil { try await add() } else { try await press() }
            try await settle()
            given = true
        }
        throw run.failed("macOS still shows \(permission.words) of \(app.name) \(on ? "off" : "on") after four tries.")
    }

    /// Takes away the entry of this one application.
    private func reset() async throws -> Bool { try await run.desk.run(["/usr/bin/tccutil", "reset", list.service, app.id]).status == 0 }

    // MARK: Builds

    /// macOS gives a permission to what fulfils a requirement on the signature. Without a certificate that is one build only:
    /// the switch stays on for the next one, but it has no permission.
    private func requirement() async throws -> String? {
        let r = try await run.desk.run(["/usr/bin/codesign", "-d", "-r-", app.path])
        return (r.output + "\n" + r.errors).split(separator: "\n").first { $0.contains("designated => ") }?.components(separatedBy: "designated => ").last
    }
    private var key: String { "\(permission.rawValue) \(app.id)" }
    private static let notes = "com.machscout.viyvm.permissions"
    private func remember(_ build: String) async throws { _ = try await run.desk.run(["/usr/bin/defaults", "write", Self.notes, key, "-string", build]) }
    private func isOld(_ build: String?) async throws -> Bool {
        guard let build else { return false }
        let r = try await run.desk.run(["/usr/bin/defaults", "read", Self.notes, key]), noted = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        // Whoever gave it by hand left no note; then only a requirement that every build changes is doubtful.
        return r.status == 0 && !noted.isEmpty ? noted != build : build.contains("cdhash")
    }

    // MARK: The list

    private func open() async throws {
        try await run.open(list.link)
        var presses = 0
        guard try await run.poll(SettingsRun.patience, { () -> Bool? in
            if try await adder() != nil { return true }
            // Pressed again when the list does not come: the first press may have been lost.
            if let button = list.button, let b = try await run.settings().first(where: { $0.role == "Button" && $0.identifier?.hasPrefix(button) == true }) { presses += 1; try await run.push(b); try await run.pause(Double(min(presses, 5))) }
            return nil
        }) == true else { throw run.failed("System Settings did not show the list of \(permission.words).") }
    }
    /// A button, or one with a menu when applications have asked for the permission lately.
    private func adder() async throws -> ElementInfo? {
        let tree = try await run.elements(SettingsRun.settings), all = tree.elements
        return all.indices.first { i in all[i].name == "Add" && ["Button", "MenuButton"].contains(all[i].role) && tree.around(i).contains { $0.identifier == run.guide.window } }.map { all[$0] }
    }

    /// True when it has the permission, false when it is in the list without it, nil when it is not there.
    private func row() async throws -> Bool? {
        // The list fills a moment after its button is there.
        try await run.poll(on ? 3 : 10) { try now(try await run.settings()) }
    }
    private func now(_ all: [ElementInfo]) throws -> Bool? { list.kind == .details ? try details(all) == nil ? nil : true : try run.toggle(app.names, in: all).map(SettingsRun.isOn) }
    private func details(_ all: [ElementInfo]) throws -> ElementInfo? { try run.only(all.filter { e in app.names.contains { e.identifier == "\($0)_Details" } }, app.name) }

    private func press() async throws {
        let all = try await run.settings()
        guard let e = try list.kind == .details ? details(all) : run.toggle(app.names, in: all) else { return }
        run.did(list.kind == .details ? "Details" : "switch \(on ? "on" : "off")")
        try await run.push(e)
    }

    private func add() async throws {
        guard let plus = try await adder() else { return }
        run.did("Add"); try await run.push(plus)
        // The password or a menu may come before the panel.
        var looks = 0
        guard try await run.poll(40, { () -> Bool? in
            if try await run.password() { return nil }
            let all = try await run.settings()
            if all.contains(where: { $0.identifier == "open-panel" }) { return true }
            if let item = all.first(where: { $0.role == "MenuItem" && $0.name == "Choose App…" && ($0.frame?.height ?? 0) > 0 }) { try await run.push(item); try await run.pause(0.3); return nil }
            // Nothing at all came: the press was lost.
            looks += 1
            if looks % 40 == 0, !all.contains(where: { $0.role == "Sheet" }), let plus = try await adder() { try await run.push(plus) }
            return nil
        }) == true else { throw run.failed("System Settings opened no panel to choose \(app.name).") }
        func field() async throws -> ElementInfo? { try await run.settings().first { $0.identifier == "PathTextField" } }
        // Not with keys: those are of the US keyboard, and a name may be written in any alphabet.
        // System Settings may be too busy to show its elements for some seconds after that, so what is in the field is looked at until it is there.
        guard try await run.poll(30, { () -> Bool? in
            guard let now = try await field() else {
                try await run.input([.key("cmd+shift+g")])
                _ = try await run.poll(5) { try await field() }
                return nil
            }
            if now.value?.string == app.path { return true }
            // The panel may have made another field: once more.
            do { try await run.desk.source.act(ElementActionRequest(ref: now.ref, action: .setValue, value: .string(app.path))) } catch let e as ViyError where e.code == .actionUnsupported {}
            _ = try await run.poll(3) { try await field()?.value?.string == app.path ? true : nil }
            return nil
        }) == true else { throw run.failed("The panel of System Settings did not take the path \(app.path).") }
        // Until the place is found, Return would do nothing.
        _ = try await run.poll(30) { try await run.settings().contains { $0.role == "Row" && $0.depth > 2 && $0.states.contains("selected") } ? true : nil }
        try await run.input([.key("return")])
        guard try await run.poll(30, { try await field() == nil ? true : nil }) == true else { throw run.failed("The panel of System Settings did not find \(app.path).") }
        guard let open = try await run.poll(30, { try await run.settings().first { $0.identifier == "OKButton" && !$0.states.contains("disabled") } }) else { throw run.failed("The panel of System Settings does not open \(app.path).") }
        try await run.click(open)
        run.did("choose \(app.path)")
    }

    // MARK: Questions

    /// Goes through whatever is asked until the list says that it is so.
    private func settle() async throws {
        var calm = 0, idle = 0
        let done = try await run.poll(90) { () -> Bool? in
            if try await run.password() { calm = 0; return nil }
            let all = try await run.settings()
            guard all.contains(where: { $0.role == "Sheet" }) else {
                let state = try now(all)
                // The question for the password comes a moment after the switch has moved.
                if (state == true) == on { calm += 1; try await run.pause(0.5); return calm > 3 ? true : nil }
                calm = 0
                // Added by hand, it may come into the list switched off; and a press may be lost while System Settings is busy.
                idle += state == nil ? 0 : 1
                if state == !on, idle == 1 && run.steps.last?.hasPrefix("choose") == true || idle % 8 == 0 { try await press() }
                try await run.pause(0.5)
                return nil
            }
            calm = 0; idle = 0
            if let b = all.first(where: { leadsOn($0) }) ?? (!on && list.kind == .details ? all.first { $0.role == "Button" && $0.name == "Done" } : nil) { run.did(b.name ?? "Remove Access"); try await run.push(b) }
            // Sheets change with an animation, and a step pressed twice would undo itself.
            try await run.pause(0.6)
            return nil
        }
        guard done == true else { throw run.failed("\(permission.words) of \(app.name) was not switched \(on ? "on" : "off").") }
    }
    private func leadsOn(_ b: ElementInfo) -> Bool {
        guard b.role == "Button", !b.states.contains("disabled") else { return false }
        return b.name.map { run.guide.onward.contains($0) || $0.hasPrefix("OK, ") } == true || !on && b.identifier == "AccessibilityDestinationsSheet_GlobalRow"
    }
}
