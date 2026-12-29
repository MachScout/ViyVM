import Foundation
import ViyCore
import ViyProtocol

/// The question "“X” Would Like to Filter Network Content".
@MainActor struct FilterApproval {
    let run: SettingsRun, app: PermissionSubject
    /// The question comes about a second after the extension runs.
    static let patience = 15.0

    func change() async throws -> (granted: Bool, state: String) {
        let before = try await state()
        guard run.on else {
            guard before == true else { return (false, before == nil ? "no filter" : "disabled") }
            guard try await switched() else { throw run.failed("System Settings shows no filter of \(app.app).") }
            return try await end()
        }
        // A question on the screen is answered even when an older filter is on: until then the application waits.
        guard try await run.poll(before == true ? 1 : before == false ? 5 : Self.patience, { try await answer() }) == true else {
            if before == true { return (true, "enabled") }
            // Switched off before in System Settings: then nobody asks.
            if before == false, try await switched() { return try await end() }
            throw ViyError(.permissionNotAsked, "macOS does not ask whether \(app.app) may filter the network.", hint: "Its system extension has to run first (system_extension), and then the application has to turn its filter on. Look at what it shows, then call this again.")
        }
        return try await end()
    }
    private func end() async throws -> (granted: Bool, state: String) {
        let now = try await run.poll(20) { try await state() == run.on ? run.on : nil } ?? !run.on
        return (now, now ? "enabled" : run.on ? "allowed, but the filter is not on" : "disabled")
    }

    /// Network, Filters, and the menu in the row of the application. False when it has no row there.
    private func switched() async throws -> Bool {
        try await run.desk.checkPassword()
        try await run.open(SettingsGuide.network)
        func row(_ all: [ElementInfo]) throws -> ElementInfo? {
            let rows = all.indices.filter { SettingsRun.says(all[$0]).map { $0 == app.id || $0 == app.app } == true }.compactMap { i in all[i...].firstIndex { $0.role == "PopUpButton" } }
            return try run.only(Set(rows).sorted().map { all[$0] }, app.app)
        }
        // The section comes with the rest of the list; when that is there without it, there is none.
        var without = 0
        let found = try await run.poll(SettingsRun.patience) { () -> Bool? in
            let all = try await run.settings()
            if try row(all) != nil { return true }
            if let b = all.first(where: { b in b.role == "Button" && run.guide.filters.contains { b.name?.hasPrefix($0) == true } }) { try await run.push(b); try await run.pause(1) } else if all.contains(where: { $0.role == "Button" && $0.name?.hasPrefix("Firewall") == true }) {
                without += 1
                if without > 5 { return false }
                try await run.pause(0.5)
            }
            return nil
        }
        guard found == true else { return false }
        let word = run.on ? "Enabled" : "Disabled"
        let done = try await run.poll(60) { () -> Bool? in
            if try await run.password() { return nil }
            if try await state() == run.on { return true }
            let all = try await run.settings()
            if let item = all.first(where: { $0.role == "MenuItem" && $0.name == word }) { try await run.push(item); run.did(word); try await run.pause(1.5) } else if let menu = try row(all) { try await run.push(menu); try await run.pause(0.7) }
            return nil
        }
        guard done == true else { throw run.failed("The filter of \(app.app) was not switched \(run.on ? "on" : "off").") }
        try await run.close()
        return true
    }

    private func answer() async throws -> Bool? {
        guard await run.shows(SettingsRun.notes) else { return nil }
        let tree = try await run.elements(SettingsRun.notes), all = tree.elements
        for w in all.indices where all[w].isWindow {
            let inside = tree.inside(w).map { all[$0] }
            guard inside.contains(where: { SettingsRun.says($0).map(asks) == true }), let b = inside.first(where: { $0.role == "Button" && $0.name == "Allow" }) else { continue }
            run.did("Allow"); try await run.push(b)
            _ = try await run.poll(10) { await run.shows(SettingsRun.notes) ? nil : true }
            return true
        }
        return nil
    }
    /// The whole sentence: another application may ask the same at the same time.
    private func asks(_ text: String) -> Bool { text.compare("\(SettingsRun.quoted(app.app)) Would Like to Filter Network Content", options: .caseInsensitive) == .orderedSame }

    /// Nil when macOS has no filter of the application.
    private func state() async throws -> Bool? {
        let r = try await run.desk.run(["/usr/bin/plutil", "-convert", "xml1", "-o", "-", "/Library/Preferences/com.apple.networkextension.plist"])
        // Without any filter there is no file.
        return r.status == 0 ? Self.isOn(r.output, app.extensions + [app.id]) : nil
    }

    /// The file is an archive of objects that point to each other by number.
    static func isOn(_ xml: String, _ ids: [String]) -> Bool? {
        // By its own name the reader would turn a pointer into something that can't be read.
        guard let file = try? PropertyListSerialization.propertyList(from: Data(xml.replacing("CF$UID", with: "to").utf8), format: nil) as? [String: Any], let all = file["$objects"] as? [Any] else { return nil }
        func at(_ v: Any?) -> Any? {
            guard let n = (v as? [String: Any])?["to"] as? Int else { return v }
            return all.indices.contains(n) ? all[n] : nil
        }
        let found: [Bool] = all.compactMap { o in
            guard let o = o as? [String: Any], let filter = at(o["ContentFilter"]) as? [String: Any] else { return nil }
            let provider = at(filter["Provider"]) as? [String: Any]
            let names = [at(o["Application"]), at(provider?["DataProviderBundleIdentifier"]), at(provider?["PacketProviderBundleIdentifier"]), at(provider?["PluginType"])].compactMap { $0 as? String }
            return names.contains(where: ids.contains) ? at(filter["Enabled"]) as? Bool ?? false : nil
        }
        return found.isEmpty ? nil : found.contains(true)
    }
}
