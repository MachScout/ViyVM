import ViyProtocol

/// What `systemextensionsctl list` tells.
struct SystemExtensionList: Equatable {
    struct Item: Equatable {
        /// `com.apple.system_extension.endpoint_security` or another kind; the heading it stands under.
        var kind, id, version, name: String
        /// In the words of macOS, for example `activated waiting for user`.
        var state: String
        var isOn: Bool { state == "activated enabled" }
        var waits: Bool { state.contains("waiting for user") }
        /// Older versions stay in the list until the next restart.
        var isGone: Bool { state.hasPrefix("terminated") || state.contains("uninstall") }
    }
    var items: [Item] = []

    init(_ text: String) {
        var kind = ""
        for line in text.split(separator: "\n") {
            if line.hasPrefix("--- ") { kind = line.dropFirst(4).split(separator: " ").first.map(String.init) ?? ""; continue }
            let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard c.count >= 6, c[2] != "teamID", let state = c.last, state.hasPrefix("["), state.hasSuffix("]") else { continue }
            let named = c[3].split(separator: " ", maxSplits: 1).map(String.init)
            items.append(Item(kind: kind, id: named.first ?? "", version: named.count > 1 ? String(named[1].dropFirst().dropLast()) : "", name: c[4], state: String(state.dropFirst().dropLast())))
        }
    }

    @MainActor static func read(_ run: SettingsRun) async throws -> SystemExtensionList {
        let r = try await run.desk.run(["/usr/bin/systemextensionsctl", "list"])
        guard r.status == 0 else { throw run.failed("systemextensionsctl list failed: \(r.errors.isEmpty ? r.output : r.errors)") }
        return SystemExtensionList(r.output)
    }

    /// Those that count for an application, without what is on its way out.
    func of(_ ids: [String]) -> [Item] { items.filter { ids.contains($0.id) && !$0.isGone } }
}
