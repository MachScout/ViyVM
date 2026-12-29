import AppKit
import ViyGuestCore
import ViyProtocol

/// Answers `elements.get` and `element.act`.
enum Elements {
    private static let refs = RefTable<Element>()

    static func trusted() throws {
        guard AXIsProcessTrusted() else {
            throw ViyError(.accessibilityNotGranted, "ViyGuestTools has no Accessibility permission in this VM.",
                           hint: "Use an image made with it, or a screenshot and mouse and keyboard input.")
        }
    }

    static func get(_ r: ElementsRequest) throws -> ElementList { try read(r).labelled() }

    private static func read(_ r: ElementsRequest) throws -> ElementList {
        try trusted()
        guard [r.scope != nil, r.window != nil, r.ref != nil, r.app != nil].filter({ $0 }).count <= 1 else { throw ViyError(.badRequest, "Give only one of scope, window, ref and app.") }
        let limits = try TreeLimits(r), listed = Windows.map()
        var reader = TreeReader<Element>(limits: limits) { refs.ref($0, $1, $2) }
        var out = ElementList(elements: [])

        func read(_ pid: Int32, _ roots: () throws -> [Element]) {
            var fine = true
            do { fine = reader.read(try roots()) } catch AXFailure.timeout { fine = false } catch {}
            if !fine { out.unresponsive.append(NSRunningApplication(processIdentifier: pid).map(AppInfo.init) ?? AppInfo(pid: pid, name: "?")) }
        }
        func prepare(_ pid: Int32) {
            guard let app = NSRunningApplication(processIdentifier: pid) else { return }
            BrowserSupport.prepare(app, seconds: limits.seconds)
            // The time for reading begins when there is something to read.
            reader = TreeReader<Element>(limits: limits) { refs.ref($0, $1, $2) }
        }

        if let ref = r.ref {
            let node = try ElementActor(refs: refs).check(ref).node
            if let pid = node.pid { read(pid) { [node] } }
        } else if let id = r.window {
            guard let w = listed.first(where: { $0.id == id }) else { throw ViyError(.windowNotFound, "There is no window \"\(id)\" on the screen.", hint: "See the windows with: viy state") }
            prepare(w.app.pid)
            guard let found = AXWindows.of(w.app.pid, listed: listed, also: try? AXWindows.focused(w.app.pid, listed)).first(where: { $0.id == id }) else {
                throw ViyError(.windowNotFound, "Accessibility does not show \"\(id)\" of \(w.app.name).", hint: "Try the scope screen, or a screenshot.")
            }
            out.app = w.app; out.window = w; out.window?.title = found.title
            read(w.app.pid) { [found.element] }
        } else if let name = r.app {
            // Nothing is said about an application that does not run: `app` stays empty.
            let apps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && AppInfo($0).isCalled(name) }
            out.app = apps.first.map(AppInfo.init)
            for app in apps { BrowserSupport.prepare(app, seconds: limits.seconds) }
            reader = TreeReader<Element>(limits: limits) { refs.ref($0, $1, $2) }
            for app in apps {
                read(app.processIdentifier) {
                    let e = Element(pid: app.processIdentifier)
                    var roots = try e.elements(kAXWindowsAttribute) ?? []
                    // Its icons in the menu bar are asked for by name; the menu bar itself has the scope menu_bar.
                    let icons = try e.element("AXExtrasMenuBar")
                    // Applications leave some windows out of their list, and open menus are never in it.
                    let more = [try AXWindows.focused(app.processIdentifier, listed)].compactMap { $0 } + (try e.elements(kAXChildrenAttribute) ?? [])
                    for m in more where !roots.contains(m) { if try m.read(kAXRoleAttribute) as? String != kAXMenuBarRole { roots.append(m) } }
                    if let icons { roots.append(icons) }
                    return roots
                }
            }
        } else {
            func focused() {
                guard let app = AXWindows.activeApp(listed) else { return }
                out.app = AppInfo(app); prepare(app.processIdentifier)
                read(app.processIdentifier) {
                    guard let w = try AXWindows.focused(app.processIdentifier, listed) else { return [] }
                    let found = AXWindows.of(app.processIdentifier, listed: listed, also: w).first { $0.element == w }
                    out.window = listed.first { $0.id == found?.id }; out.window?.title = found?.title
                    return [w]
                }
            }
            switch r.scope ?? .front {
            case .focused: focused()
            case .front:
                focused()
                let main = reader.elements.count
                var ends: [(ElementList, Int)] = [], done: [Element] = []
                for w in listed where w.app.pid != getpid() && w.id != out.window?.id && (w.isFloating || w.layer > 0 && w.app.bundleID == "com.apple.notificationcenterui") {
                    var root: Element?
                    read(w.app.pid) {
                        root = try floating([w], listed).first
                        guard let root, !done.contains(root) else { return [] }
                        done.append(root)
                        return [root]
                    }
                    ends.append((ElementList(elements: [], app: w.app, window: w), reader.elements.count))
                }
                var from = main
                out.floating = ends.compactMap { list, end in
                    var list = list
                    list.elements = Array(reader.elements[from..<end]); from = end
                    // Notification Center always has its window, mostly with nothing in it.
                    return list.elements.isEmpty && !(list.window?.isFloating ?? false) ? nil : list
                }
                if out.floating?.isEmpty == true { out.floating = nil }
                out.elements = Array(reader.elements[..<main]); out.truncated = reader.truncated.sorted()
                return out
            case .menuBar:
                guard let app = AXWindows.activeApp(listed) else { break }
                out.app = AppInfo(app)
                read(app.processIdentifier) { [try Element(pid: app.processIdentifier).element(kAXMenuBarAttribute)].compactMap { $0 } }
            case .screen:
                var done: Set<Int32> = [getpid()]
                for w in listed where done.insert(w.app.pid).inserted {
                    read(w.app.pid) {
                        let app = Element(pid: w.app.pid), windows = try app.elements(kAXWindowsAttribute) ?? []
                        // The Dock and the like have no windows but other contents.
                        return try windows.isEmpty ? (app.elements(kAXChildrenAttribute) ?? []).filter { try $0.facts().role != kAXMenuBarRole } : windows
                    }
                    // An open menu is in neither. Read after the windows, for some lie inside one of them and are there already.
                    let above = listed.filter { $0.app.pid == w.app.pid && $0.isFloating }
                    guard !above.isEmpty else { continue }
                    read(w.app.pid) { try floating(above, listed) }
                }
            }
        }
        out.elements = reader.elements; out.truncated = reader.truncated.sorted()
        return out
    }

    /// What Accessibility has for windows of one application that lie above the ordinary ones. Only what is open on the screen is asked for:
    /// a look for menus through the menu bar would fill closed ones too, and "File > Share" hangs for many seconds then.
    private static func floating(_ windows: [WindowInfo], _ listed: [WindowInfo]) throws -> [Element] {
        guard let pid = windows.first?.app.pid else { return [] }
        let known = AXWindows.of(pid, listed: listed)
        var out: [Element] = []
        for w in windows {
            var root = known.first { $0.id == w.id }?.element
            // Menus are not among the windows of an application.
            if root == nil, let v = w.visible { root = try Element(pid: pid).holder(at: v.x + v.width / 2, v.y + v.height / 2) }
            if let root, !out.contains(root) { out.append(root) }
        }
        return out
    }

    /// The element behind a ref, if it is still the same.
    static func node(_ ref: String) throws -> Element { try trusted(); return try ElementActor(refs: refs).check(ref).node }

    static func act(_ r: ElementActionRequest) throws -> ElementActionResult {
        try trusted()
        return try ElementActor(refs: refs).act(r)
    }
}
