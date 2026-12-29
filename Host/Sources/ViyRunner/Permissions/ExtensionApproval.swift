import Foundation
import ViyCore
import ViyProtocol

/// Lets the system extensions of an application run, after it has asked for them.
@MainActor struct ExtensionApproval {
    let run: SettingsRun, app: PermissionSubject
    private var on: Bool { run.on }

    private func items() async throws -> [SystemExtensionList.Item] { try await SystemExtensionList.read(run).of(app.extensions) }

    func change() async throws -> (granted: Bool, state: String) {
        guard !app.extensions.isEmpty else { throw ViyError(.badRequest, "\(app.name) has no system extension inside.") }
        let all = try await items()
        guard !all.isEmpty || !on else {
            throw ViyError(.permissionNotAsked, "No system extension of \(app.name) waits for permission.", hint: "The application has to ask macOS for it first: open it and go through its start, until macOS says that an extension is blocked or wants to be used. Then call this again.")
        }
        let wrong = all.filter { $0.isOn != on && (on || !$0.waits) }
        if !wrong.isEmpty {
            if case .blocked = run.guide.extensions, !on {
                throw ViyError(.badRequest, "macOS \(run.guide.version) has no switch that takes a system extension back. Nothing was done.", hint: "The application itself can remove it; deleting the application does too.")
            }
            try await run.desk.checkPassword()
            // Read anew each time: one step may settle more than one of them.
            for _ in wrong {
                guard let item = try await items().first(where: { $0.isOn != on && (on || !$0.waits) }) else { break }
                switch run.guide.extensions {
                case .sheet(let link): try await throughSheet(item, link(item.kind))
                case .blocked(let link): try await throughButton(item, link)
                }
            }
            try await run.close()
        }
        let now = try await items()
        return (!now.isEmpty && now.allSatisfy(\.isOn), now.isEmpty ? "not asked for" : now.map(\.state).joined(separator: ", "))
    }

    private func throughSheet(_ item: SystemExtensionList.Item, _ link: String) async throws {
        try await run.open(link)
        guard try await run.poll(SettingsRun.patience, { try await toggle(item) }) != nil else {
            throw run.failed("System Settings showed no switch for the extension \(item.name).")
        }
        try await settle(item) {
            guard let t = try await toggle(item), SettingsRun.isOn(t) != on else { return false }
            try await run.push(t); run.did("switch \(on ? "on" : "off") \(item.name)")
            return true
        }
        if let b = try await run.settings().first(where: { $0.role == "Button" && $0.name == "Done" }) { run.did("Done"); try await run.push(b) }
    }

    /// Only in the sheet: the list of login items behind it has a switch for the same name, which lets the application run in the background.
    private func toggle(_ item: SystemExtensionList.Item) async throws -> ElementInfo? {
        let tree = try await run.elements(SettingsRun.settings), all = tree.elements
        return try all.lastIndex { $0.role == "Sheet" }.flatMap { s in try run.toggle([item.name, item.id], in: tree.inside(s).map { all[$0] }) }
    }

    private func throughButton(_ item: SystemExtensionList.Item, _ link: String) async throws {
        try await run.open(link)
        // “X” is the application, not the extension.
        func allow() async throws -> ElementInfo? {
            let all = try await run.settings()
            guard let i = all.firstIndex(where: { SettingsRun.says($0).map { $0.contains("was blocked from loading") && $0.contains(SettingsRun.quoted(app.app)) } == true }) else { return nil }
            return all[i...].first { $0.role == "Button" && $0.name == "Allow" }
        }
        guard let first = try await run.poll(SettingsRun.patience, allow) else { throw run.failed("Privacy & Security shows no blocked software of \(run.app ?? app.app).") }
        run.did("Allow \(app.app)"); try await run.push(first)
        // When the note came in the middle, macOS took the password, left the extension off and went on showing the button.
        var steps = run.steps.count, quiet = 0
        try await settle(item) {
            quiet = steps == run.steps.count ? quiet + 1 : 0
            steps = run.steps.count
            guard quiet > 10, let b = try await allow() else { return false }
            quiet = 0
            run.did("Allow \(app.app)"); try await run.push(b)
            steps = run.steps.count
            return true
        }
    }

    /// `again` does the step once more when it had no effect, and says whether it did.
    private func settle(_ item: SystemExtensionList.Item, again: () async throws -> Bool = { false }) async throws {
        var last = item.state
        let done = try await run.poll(60) { () -> Bool? in
            if try await run.password() { return nil }
            guard let now = try await items().first(where: { $0.id == item.id && $0.kind == item.kind }) else { return on ? nil : true }
            last = now.state
            if now.isOn == on { return true }
            if try await run.dismissNote() { return nil }
            // The question for the password comes a moment after the switch has moved.
            try await run.pause(try await again() ? 1.5 : 0.4)
            return nil
        }
        guard done == true else { throw run.failed("The extension \(item.name) is still in the state \"\(last)\".") }
    }
}
