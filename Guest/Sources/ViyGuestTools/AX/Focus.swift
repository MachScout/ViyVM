import AppKit
import ViyGuestCore
import ViyProtocol

/// Answers `focus.get`: where typed text would go. It is asked before every character of a password, so it reads little.
enum Focus {
    private static let memory = FocusMemory<Element>()
    /// Their windows get the keyboard without being the active application.
    private static let system: Set<String> = ["com.apple.loginwindow", "com.apple.SecurityAgent"]

    static func get(_ r: FocusRequest) throws -> FocusInfo {
        let listed = Windows.onScreen(), first = NSWorkspace.shared.frontmostApplication, trusted = AXIsProcessTrusted()
        // Who is in front has the keyboard, however small its window is.
        let front = first.map { Windows.hasAny($0.processIdentifier) } == true ? first : AXWindows.activeApp(listed)
        let owner = SecureInput.current().pid.map { pid in NSRunningApplication(processIdentifier: pid).map(AppInfo.init) ?? SecureInput.owner(pid) }
        var app = front.map(AppInfo.init)
        if let owner, owner.bundleID.map(system.contains) == true { app = owner }

        var node: Element?, field: FocusInfo.Field?
        if trusted, let pid = app?.pid {
            node = try focused(pid)
            field = try node.flatMap { n in try asked { try n.fieldInfo() } }
        }
        // Without Accessibility the window in front is the best sign that the focus moved.
        let window = trusted && node != nil ? nil : FrontWindow.of(listed.filter { $0.app.pid == app?.pid && $0.layer < 20 })
        let token = memory.token(.init(node: node, app: app?.pid, secureOwner: owner?.pid, window: window))
        var out = FocusInfo(accessibility: trusted, app: app, secureOwner: owner, field: field, token: token)
        // Of the same element as the token. While that one has the focus, its page stays the same.
        if r.page == true, let node { let told = try? asked { try node.pageOrigin() }; out.page = if let told { told } else { "" } }
        if let ref = r.ref {
            let wanted = try Elements.node(ref)
            out.onRef = node == wanted || node.map { same($0, wanted) } == true
        }
        return out
    }

    /// Asked of the application: the system-wide element answers with an error.
    private static func focused(_ pid: Int32) throws -> Element? {
        try asked { try Element(pid: pid).element(kAXFocusedUIElementAttribute) }.flatMap { $0 }
    }

    /// Pages are busy now and then; giving up at once would stop the typing in the middle. Nil when the element is gone.
    private static func asked<T>(_ question: () throws -> T) throws -> T? {
        for _ in 0..<4 {
            do { return try question() } catch AXFailure.timeout { continue } catch { return nil }
        }
        throw ViyError(.timeout, "The application does not say where the focus is.", hint: "It may be busy or hung.")
    }

    /// Some fields give the focus to another element in the same place. One of another application, or with another name, is another field.
    private static func same(_ a: Element, _ b: Element) -> Bool {
        guard let pid = a.pid, pid == b.pid, let x = try? a.facts(), let y = try? b.facts(), let f = x.frame else { return false }
        func differ(_ p: String?, _ q: String?) -> Bool { p != nil && q != nil && p != q }
        return f == y.frame && x.role == y.role && x.subrole == y.subrole && !differ(x.name, y.name) && !differ(x.identifier, y.identifier)
    }
}
