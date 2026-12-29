import AppKit
import ViyGuestCore
import ViyProtocol

/// Windows as Accessibility sees them, matched with the window list.
enum AXWindows {
    struct Found { var element: Element; var id: String?; var title, identifier: String? }
    private static let memory = WindowMemory<Element>()
    static func keep(_ ids: Set<String>) { memory.keep(ids) }

    /// Empty when the application does not answer.
    /// `also` is one that applications leave out of their list, such as a sheet.
    static func of(_ pid: Int32, listed: [WindowInfo], also: Element? = nil) -> [Found] {
        let app = Element(pid: pid)
        var windows: [Element]
        do { windows = try app.elements(kAXWindowsAttribute) ?? [] } catch AXFailure.timeout { memory.silent(pid, at: now); return [] } catch { return [] }
        memory.answered(pid)
        if let also, !windows.contains(also) { windows.append(also) }
        var out: [Found] = [], candidates: [WindowMatch.Candidate] = []
        for w in windows {
            let frame: Rect?
            do { frame = try w.read("AXFrame").flatMap(Element.rect) } catch AXFailure.timeout { break } catch { continue }
            guard let frame else { continue }
            candidates.append(.init(number: w.windowNumber, frame: frame))
            out.append(Found(element: w, title: try? w.read(kAXTitleAttribute) as? String,
                             identifier: AXFacts(role: "", identifier: try? w.read(kAXIdentifierAttribute) as? String).given))
        }
        for (i, id) in WindowMatch.ids(candidates, in: listed.filter { $0.app.pid == pid }).enumerated() { out[i].id = id }
        for f in out { if let id = f.id { memory.learn(id, title: f.title, identifier: f.identifier, node: f.element) } }
        return out
    }

    /// Whether an application has this window in its list, as also one that is minimized or hidden with it. Nil when it does not say.
    static func has(_ id: String, _ pid: Int32) -> Bool? {
        guard memory.mayAsk(pid, at: now) else { return nil }
        do {
            guard let windows = try Element(pid: pid).elements(kAXWindowsAttribute) else { return nil }
            memory.answered(pid)
            let numbers = windows.map(\.windowNumber)
            return numbers.contains(UInt32(id.dropFirst())) ? true : numbers.contains(nil) ? nil : false
        } catch AXFailure.timeout { memory.silent(pid, at: now); return nil } catch { return nil }
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// The application the user works with. A helper without a window can be in front; then it is the one with the menu bar.
    static func activeApp(_ listed: [WindowInfo]) -> NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.activationPolicy == .regular || listed.contains(where: { $0.app.pid == front?.processIdentifier }) { return front }
        return NSWorkspace.shared.menuBarOwningApplication ?? front
    }

    /// The window that has the focus, or had it when a menu was opened: on macOS 13 the menu File of Finder, with its row of tags, is a window for Accessibility
    /// and takes the focus, but its items are not in that window.
    static func focused(_ pid: Int32, _ listed: [WindowInfo]) throws -> Element? {
        let app = Element(pid: pid)
        guard let w = try app.element(kAXFocusedWindowAttribute) else { return try app.element(kAXMainWindowAttribute) }
        let menus = listed.filter { $0.app.pid == pid && $0.layer == Int(CGWindowLevelForKey(.popUpMenuWindow)) }
        guard !menus.isEmpty, let n = w.windowNumber, let v = menus.first(where: { $0.id == "w\(n)" })?.visible,
              try app.holder(at: v.x + v.width / 2, v.y + v.height / 2)?.read(kAXRoleAttribute) as? String == kAXMenuRole else { return w }
        let main = try app.element(kAXMainWindowAttribute)
        return main == w ? nil : main
    }

    /// Adds what only Accessibility knows: titles and the focused window.
    static func enrich(_ windows: [WindowInfo], activePID: Int32?) -> [WindowInfo] {
        var focus: String?
        // Which window has the focus is asked each time: right after a key it matters most. An application that is silent is left alone for a while.
        if let pid = activePID {
            focus = memory.focus(of: pid)
            if memory.mayAsk(pid, at: now) { do {
                let answer = try focused(pid, windows)
                memory.answered(pid)
                focus = answer.flatMap { f in
                    memory.id(of: f).flatMap { id in windows.contains { $0.id == id } ? id : nil } ?? of(pid, listed: windows, also: f).first { $0.element == f }?.id
                }
                memory.focused(focus, of: pid)
            } catch AXFailure.timeout { memory.silent(pid, at: now) } catch { focus = nil } }
        }
        for (pid, own) in Dictionary(grouping: windows.filter(\.mayHaveTitle), by: \.app.pid) {
            let unknown = own.map(\.id).filter { memory.isNew($0, at: now) }
            guard !unknown.isEmpty, memory.mayAsk(pid, at: now) else { continue }
            _ = of(pid, listed: windows)
            memory.asked(unknown, at: now)
        }
        return windows.map { w in
            var w = w
            if w.mayHaveTitle { w.title = memory.title(w.id); w.identifier = memory.identifier(w.id); w.focused = w.id == focus }
            return w
        }
    }
}
