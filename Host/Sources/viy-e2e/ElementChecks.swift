import Foundation
import ViyImageBuilder
import ViyCore
import ViyProtocol

extension GuestDriver {
    func elements(_ r: ElementsRequest = .init()) throws -> ElementList { try client.call("vm.elements", r, timeout: 60).result.decode() }
}

extension LiveVM {
    func act(_ e: ElementInfo, _ a: ElementAction, _ v: JSONValue? = nil) throws -> ElementActionResult {
        let r: ElementActionResult = try client.call("vm.element_action", ElementActionRequest(ref: e.ref, action: a, value: v), timeout: 60).result.decode()
        log("\(a.rawValue) \(e.role) \"\(e.name ?? "")\": \(r.outcome.rawValue)")
        return r
    }

    /// Installs the guest tools of this build over those of the image; the permission has to stay.
    func updateTools(_ account: GuestAccount) throws {
        try open("Terminal")
        try sudo("'/Volumes/ViyVM Guest Tools/install.sh'", account, done: "ViyVM guest tools installed", 40)
        sleep(2)
        _ = try until("both parts of the new tools", 20) { try status().guest.count == 2 ? true : nil }
        try input(.key("cmd+q"), .wait(ms: 1000))
        // Closes the Finder window that was used to open Terminal.
        try input(.key("cmd+option+w"), .wait(ms: 800))
    }

    func code(_ body: () throws -> Void) -> ViyError.Code? { do { try body(); return nil } catch { return (error as? ViyError)?.code } }
}

/// The interface through Accessibility: reading, acting, events, and applications that make trouble.
func elements(_ home: Home, _ image: String) throws {
    let update = ProcessInfo.processInfo.environment["VIY_UPDATE"] == "1", account = try testAccount(home)
    let disk = Programs.guestToolsDisk
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("ax", image))) { vm in
        try vm.start(disks: update ? [disk] : [], waitForGuest: true); try vm.waitDesktop()
        if update { try vm.updateTools(account) }
        _ = try vm.until("accessibility", 10) { try vm.status().accessibility == true ? true : nil }

        func run(_ shell: String) throws { let r = try vm.exec("/bin/sh", "-c", shell); guard r.status == 0 else { throw Failure("\(shell): \(r)") } }
        func event(_ what: String, _ type: EventType, since: String, _ fits: (GuestEvent) -> Bool = { _ in true }) throws -> GuestEvent {
            try vm.until(what, 8) { try vm.events(since: since, [type]).events.map(\.event).first(where: fits) }
        }
        func find(_ what: String, _ r: ElementsRequest = .init(), _ seconds: Double = 8, _ fits: (ElementInfo) -> Bool) throws -> ElementInfo {
            try vm.until(what, seconds) { try vm.elements(r).elements.first(where: fits) }
        }

        // TextEdit: a title, the text field, a menu item.
        let file = "/Users/Shared/viy-test.txt"
        try run("echo old > \(file); open -a TextEdit \(file)")
        let w = try vm.until("focused window with its title", 15) {
            try vm.status().windows?.first { $0.app.name == "TextEdit" && $0.focused == true && $0.title?.contains("viy-test") == true }
        }
        let began = Date(), list = try vm.elements(.init(window: w.id))
        vm.log(String(format: "%d elements in %.0f ms, title %@, truncated %@", list.elements.count, Date().timeIntervalSince(began) * 1000, w.title ?? "nil", "\(list.truncated)"))
        guard let area = list.elements.first(where: { $0.role == "TextArea" }), area.value == .string("old\n"), area.actions.contains("set_value"), list.window?.id == w.id, list.truncated.isEmpty else {
            throw Failure("no text area: \(list.elements)")
        }
        let set = try vm.act(area, .setValue, .string("new text"))
        guard set.outcome == .changed, set.element?.value == .string("new text"), set.element?.ref == area.ref else { throw Failure("\(set)") }
        let menu = ElementsRequest(scope: .menuBar)
        let save = try find("menu item Save", menu) { $0.role == "MenuItem" && $0.name?.hasPrefix("Save") == true && $0.actions.contains("press") && !$0.states.contains("disabled") }
        _ = try vm.act(save, .press)
        _ = try vm.until("the file has the new text", 8) { try vm.exec("/bin/cat", file).output == "new text" ? true : nil }

        // Focus, titles, menus, sheets.
        var cursor = try vm.events().cursor
        try run("open /Applications")
        let finder = try event("focus event", .windowFocused, since: cursor) { $0.window?.app.name == "Finder" }.window!
        guard finder.title == "Applications", finder.focused == true else { throw Failure("focus: \(finder)") }
        try vm.input(.key("cmd+up"))
        let titled = try event("title event", .windowTitleChanged, since: cursor) { $0.window?.app.name == "Finder" }
        guard titled.source == .ax, titled.window?.title != "Applications", titled.window?.title?.isEmpty == false else { throw Failure("title: \(titled)") }
        vm.log("new title \"\(titled.window!.title!)\"")
        try vm.input(.key("cmd+w"))
        try run("open -a TextEdit")
        _ = try event("focus is back", .windowFocused, since: cursor) { $0.window?.id == w.id }
        let bar = try find("menu File", menu) { $0.role == "MenuBarItem" && $0.name == "File" }
        cursor = try vm.events().cursor
        try vm.input(.click(x: bar.frame!.x + bar.frame!.width / 2, y: bar.frame!.y + bar.frame!.height / 2))
        let opened = try event("menu opened", .menuOpened, since: cursor)
        guard opened.details == "File" else { throw Failure("menu without its title: \(opened)") }
        try vm.input(.key("escape"))
        _ = try event("menu closed", .menuClosed, since: cursor)
        try vm.input(.key("cmd+n"), .wait(ms: 1200), .type("draft"), .key("cmd+s"))
        let sheet = try event("sheet", .sheetOpened, since: cursor)
        vm.log("sheet \(sheet.details ?? "nil") of \(sheet.window?.id ?? "nil")")
        guard sheet.app?.name == "TextEdit", sheet.window?.app.name == "TextEdit" else { throw Failure("sheet: \(sheet)") }
        try vm.input(.wait(ms: 500), .key("escape"), .wait(ms: 800))

        // Limits, wrong requests, and a ref whose element is gone.
        let short = try vm.elements(.init(window: w.id, limit: 3))
        guard short.elements.count == 3, short.truncated == ["limit"] else { throw Failure("limit: \(short.truncated)") }
        guard vm.code({ _ = try vm.elements(.init(window: "w99999999")) }) == .windowNotFound,
              vm.code({ _ = try vm.elements(.init(limit: 0)) }) == .badRequest,
              vm.code({ _ = try vm.act(list.elements.first { $0.role == "Window" }!, .press) }) == .actionUnsupported else { throw Failure("wrong requests were accepted") }

        // A hung application is named, the others are still read.
        try run("pkill -STOP -x TextEdit")
        let hungFrom = Date(), hung = try vm.elements(.init(scope: .screen)), took = Date().timeIntervalSince(hungFrom)
        let alive = try vm.status()
        try run("pkill -CONT -x TextEdit")
        vm.log(String(format: "with TextEdit hung: %.1f s, %d elements, no answer from %@", took, hung.elements.count, "\(hung.unresponsive.map(\.name))"))
        guard hung.unresponsive.map(\.name) == ["TextEdit"], hung.elements.contains(where: { $0.role == "DockItem" }), took < 5, alive.windows?.contains(where: { $0.id == w.id }) == true else { throw Failure("hung: \(hung.unresponsive), status \(alive.unavailable)") }
        try run("pkill -9 -x TextEdit")
        _ = try vm.until("refs of a closed application are stale", 8) { vm.code { _ = try vm.act(area, .focus) } == .staleRef ? true : nil }

        try page(vm, "Safari", event: find)
        try vm.stop()
    }
}

/// A page with a form: its elements, a button that changes the text, and a password that must never come out.
private func page(_ vm: LiveVM, _ app: String, path: String? = nil, arguments: String = "", event find: (String, ElementsRequest, Double, (ElementInfo) -> Bool) throws -> ElementInfo) throws {
    let html = """
    <title>ViyVM page</title><h1>Form</h1><label>Mail <input id=m value=start></label><label>Secret <input type=password value=viyhidden1></label>
    <label><input value=7> Kilometres</label><label><input type=password value=viyhidden1> Code</label><label>Size <select><option>Small<option>Large</select></label>
    <button onclick=\\"document.getElementById('o').textContent='Got '+document.getElementById('m').value\\">Send</button><p id=o>Nothing yet</p>
    """
    let made = try vm.exec("/bin/sh", "-c", "echo \"\(html)\" > /Users/Shared/viy-test.html; open -a '\(path ?? app)' /Users/Shared/viy-test.html \(arguments)")
    guard made.status == 0 else { throw Failure("\(app): \(made)") }
    let began = Date()
    let button = try find("\(app): button of the page", .init(), 30) { $0.role == "Button" && $0.name == "Send" }
    vm.log(String(format: "%@: page after %.1f s", app, Date().timeIntervalSince(began)))
    // The page may still be loading, but what comes out must never have the password.
    let list = try vm.until("\(app): whole page", 8) {
        let l = try vm.elements()
        guard !"\(l)".contains("viyhidden1") else { throw Failure("\(app): the password came out") }
        return l.truncated.isEmpty && l.elements.contains { $0.states.contains("secure") } ? l : nil
    }
    for e in list.elements.drop(while: { $0.role != "WebArea" }).prefix(20) { vm.log("  \(e.role) \"\(e.name ?? "")\" \(e.value.map { "\($0)" } ?? "") \(e.states) \(e.actions)") }
    guard let secret = list.elements.first(where: { $0.states.contains("secure") }), secret.value == nil, secret.name == "Secret" else { throw Failure("\(app): password field") }
    guard let mail = list.elements.first(where: { $0.role == "TextField" && $0.name == "Mail" && $0.value == .string("start") }) else { throw Failure("\(app): no text field") }
    // What stands in a control is no part of its name, also when it stands before its label. Other browsers have rules of their own.
    if app == "Safari", let missing = (["Kilometres", "Code", "Size"] as [String]).first(where: { n in !list.elements.contains { ["TextField", "PopUpButton"].contains($0.role) && ($0.name ?? $0.label) == n } }) {
        throw Failure("Safari: no control \"\(missing)\"")
    }
    guard try vm.act(mail, .setValue, .string("me")).element?.value == .string("me") else { throw Failure("\(app): value not set") }
    _ = try vm.act(button, .press)
    _ = try find("\(app): the page changed", .init(), 8) { $0.role == "StaticText" && $0.value == .string("Got me") }
}

/// The same page in a browser that comes on a disk: viy-e2e browser <ax image> <disk image> <path of the application in the VM>
func browser(_ home: Home, _ image: String, disk: URL, path: String) throws {
    let update = ProcessInfo.processInfo.environment["VIY_UPDATE"] == "1", account = try testAccount(home)
    let tools = Programs.guestToolsDisk
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("browser", image))) { vm in
        try vm.start(disks: update ? [tools, disk] : [disk], waitForGuest: true); try vm.waitDesktop()
        if update { try vm.updateTools(account) }
        _ = try vm.until("accessibility", 10) { try vm.status().accessibility == true ? true : nil }
        try page(vm, URL(filePath: path).deletingPathExtension().lastPathComponent, path: path,
                 arguments: "--args --no-first-run --no-default-browser-check --use-mock-keychain --user-data-dir=/Users/Shared/viy-browser") { what, r, seconds, fits in
            try vm.until(what, seconds) { try vm.elements(r).elements.first(where: fits) }
        }
        try vm.stop()
    }
}
