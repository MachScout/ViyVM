import Foundation
import ViyCore
import ViyProtocol

/// Choosing a file by its path in the open or save panel on the screen, the way a person does it with Cmd+Shift+G.
extension InputRun {
    /// `within` is for the panel to come. In a save panel the file gets this name in this folder.
    func choose(_ path: String, within: Double) async throws -> ElementInfo {
        let panel = try await until(within) { all in all.elements.first { $0.isWindow && ["open-panel", "save-panel"].contains($0.identifier) } }
        guard let panel else {
            throw ViyError(.elementNotFound, "There is no open or save panel after \(ElementFinder.short(within)) s.", hint: "Open it first, for example with cmd+o. Only panels of macOS itself are known.")
        }
        let save = panel.identifier == "save-panel", slash = path.lastIndex(of: "/")!, name = String(path[path.index(after: slash)...])
        let place = try await source.resolve(save ? String(path[...slash]) : path)
        do { try await go(to: place, told: path) } catch let e as ViyError where e.code != .personInControl {
            // The field for the path must not stay open and take what comes next.
            if let all = try? await look(), Self.field(in: all) != nil { try await send(plan.steps([.key("escape")])) }
            throw e
        }
        if save {
            func shown(_ all: ElementTree) -> String? { all.elements.first { $0.identifier == "saveAsNameTextField" }?.value?.string }
            try await click(.init(id: "saveAsNameTextField"))
            guard try await enter(name, into: "saveAsNameTextField") else {
                let now = (try? await look()).flatMap(shown)
                throw ViyError(.timeout, "The panel did not take the name \"\(name)\"" + (now.map { ", it has \"\($0)\"" } ?? "") + ". Nothing was saved, and it is still open.")
            }
        }
        try await click(.init(role: "Button", id: "OKButton"))
        let left = try await until(panelStep) { all in all.elements.contains { $0.ref == panel.ref } ? nil : true }
        guard left == true else {
            let list = try? await look()
            throw ViyError(.timeout, "\(path) was given to the panel, but it is still open." + ElementFinder.instead(of: ElementTarget(), list?.elements ?? [], source), hint: "Look at the screen: it may ask something, or not take this file.")
        }
        return panel
    }

    private static func field(in all: ElementTree) -> ElementInfo? { all.elements.first { $0.identifier == "PathTextField" } }

    private func go(to place: PanelPlace, told whole: String) async throws {
        try await send(plan.steps([.key("cmd+shift+g")]))
        guard try await until(panelStep, Self.field) != nil else { throw ViyError(.timeout, "The panel did not open its field for a path.") }
        guard try await enter(place.path, into: "PathTextField") else { throw ViyError(.timeout, "The panel did not take the path \(whole).") }
        // Return takes what is selected in the list, and until the list belongs to the path that may be something else.
        guard try await until(panelStep, { Self.proposal(in: $0).flatMap { place.isAt($0) ? true : nil } }) == true else {
            let other = (try? await look()).flatMap(Self.proposal)
            throw ViyError(.elementNotFound, "The panel finds nothing at \(whole) in the VM." + (other.map { " It proposes \($0)." } ?? ""))
        }
        try await send(plan.steps([.key("return")]))
        guard try await until(panelStep, { Self.field(in: $0) == nil ? true : nil }) == true else { throw ViyError(.timeout, "The panel did not go to \(whole).") }
    }

    /// The whole path of the selected proposal below the field. For a path that is there the first one is selected, the place itself;
    /// for another one there is none, or something else that begins like it.
    private static func proposal(in all: ElementTree) -> String? {
        guard let field = all.elements.firstIndex(where: { $0.identifier == "PathTextField" }),
              let sheet = all.elements[..<field].indices.last(where: { all.elements[$0].isWindow && all.inside($0).contains(field) }),
              let row = all.inside(sheet).first(where: { all.elements[$0].role == "Row" && all.elements[$0].states.contains("selected") }) else { return nil }
        return all.elements[all.inside(row)].lazy.compactMap(\.identifier).first { $0.hasPrefix("/") }
    }

    private func click(_ t: ElementTarget) async throws {
        let f = try await ElementFinder(source: source, interval: interval).find(t, within: panelStep)
        try await send(plan.steps([.click(x: f.point.x, y: f.point.y)]))
    }

    /// In place of what is in the field, until the field has it. Through Accessibility and not with keys: in an application without an Edit
    /// menu Cmd+A does nothing, so the text would come behind what was there, and a field may be on the screen before it takes keys.
    /// False when it never has the text.
    private func enter(_ text: String, into id: String) async throws -> Bool {
        func field(_ all: ElementTree) -> ElementInfo? { all.elements.first { $0.identifier == id } }
        for _ in 1...3 {
            // System Settings of 27.3.1 showed no elements for more than 3 s after it had taken a path.
            guard let now = try await until(panelStep, field) else { return false }
            // The panel made another field, or is busy: once more.
            do { try await source.act(ElementActionRequest(ref: now.ref, action: .setValue, value: .string(text))) } catch let e as ViyError where [.staleRef, .timeout, .actionUnsupported].contains(e.code) {}
            // The same letters may be written in two ways, and == does not tell them apart.
            if try await until(2, { field($0)?.value?.string == text ? true : nil }) == true { return true }
        }
        return false
    }

    private func look() async throws -> ElementTree { ElementTree(try await source.elements(ElementsRequest(identified: true, limit: 5000, seconds: 3)).all) }

    /// Nil when it did not come in time.
    private func until<T>(_ seconds: Double, _ check: (ElementTree) -> T?) async throws -> T? {
        let began = ContinuousClock.now
        while true {
            // A person in control ends it here too.
            try await send([])
            do { if let found = check(try await look()) { return found } } catch let e as ViyError where [.timeout, .guestNotConnected, .windowNotFound].contains(e.code) {}
            guard began.duration(to: .now) < .seconds(seconds) else { return nil }
            try await Task.sleep(for: .seconds(interval))
        }
    }
}

/// A path in the VM as its files have it.
struct PanelPlace: Equatable {
    /// Without `~`, and without the link when the file itself is one: the panels of macOS propose nothing for it.
    var path: String
    /// Without links too.
    var real: String

    /// Whether a path that the panel tells is this place: as it was given or without links. The case does not count, as for the disk.
    func isAt(_ other: String) -> Bool { [path, real].map(Self.plain).contains(Self.plain(other)) }

    private static func plain(_ s: String) -> String {
        let p = "/" + s.split(separator: "/").joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
        return ["/tmp", "/var", "/etc"].contains { p == "/private" + $0 || p.hasPrefix("/private" + $0 + "/") } ? String(p.dropFirst("/private".count)) : p
    }

    /// For zsh in the VM: both ways to write its argument, with a 0 byte after each.
    static let script = #"p=$1; [[ $p == "~/"* ]] && p=$HOME/${p#"~/"}; [[ -h $p && ! -d $p ]] && p=${p:A}; printf '%s\0' "$p" "${p:A}""#
    init(path: String, real: String) { self.path = path; self.real = real }
    /// Nil for anything else than what the script prints.
    init?(printed: String) {
        let parts = printed.split(separator: "\0", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2].isEmpty, parts[0].hasPrefix("/"), parts[1].hasPrefix("/") else { return nil }
        self.init(path: String(parts[0]), real: String(parts[1]))
    }
}
