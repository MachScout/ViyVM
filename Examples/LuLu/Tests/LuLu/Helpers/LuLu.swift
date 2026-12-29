import Testing
import ViyTest

/// LuLu in the VM: its icon in the menu bar, its windows and its questions.
struct LuLu: Sendable {
    let vm: VM
    init(vm: VM = .current) { self.vm = vm }

    var app: App { vm.app(id: LuLuApp.id) }
    var icon: Element { app.element("MenuBarItem") }

    /// LuLu at work and without windows. It starts at login, but maybe after the machine was ready, and then it was ended between two tests.
    static func ready() async throws -> LuLu {
        let lulu = LuLu()
        var fresh = try await lulu.runs()
        if fresh { fresh = try await lulu.app.window().all().isEmpty }
        if !fresh { try await lulu.restart() }
        try await lulu.icon.expect(.exists, within: 60)
        return lulu
    }

    func runs() async throws -> Bool { try await vm.run("pgrep -x LuLu").status == 0 }

    func restart() async throws {
        try await app.kill()
        try await app.expect(.gone)
        try await vm.launch(LuLuApp.id)
        try await icon.expect(.exists, within: 60)
        // It tells for some seconds where its icon is, and that lies over other windows.
        let hello = app.text("LuLu up & running!")
        try await hello.expect(.exists)
        try await hello.expect(.gone, within: 20)
    }

    // MARK: First run

    /// TC-01 from the copy in /Applications to the icon in the menu bar.
    func firstRun() async throws {
        try await vm.updateTools()
        try await vm.install(LuLuApp.bundle)
        try await vm.launch(LuLuApp.id)
        let welcome = app.window(containing: "LuLu v")
        let next = welcome.button("Next")
        try await next.click(within: 30)
        try await answer("would like to use a new endpoint security extension", "OK", within: 60)
        try await next.expect(.disabled)
        try await vm.grant(.systemExtension, to: LuLuApp.id)
        try await vm.grant(.networkFilter, to: LuLuApp.id)
        // System Settings would cover the window.
        try await vm.app(id: "com.apple.systempreferences").kill()
        try await welcome.text("Granted")[1].expect(.exists, within: 60)
        try await next.click()

        for title in ["Allow Apple Programs", "Allow Already Installed Programs", "Allow DNS Traffic"] {
            try await welcome.button(title).expect(.value(1))
        }
        try await next.click()
        try await welcome.button("Done").click()
        try await welcome.expect(.gone)
        try await icon.expect(.exists, within: 60)
        try await closeNotice()
        // Half a minute after each start it looks for an update, and asks about itself then, in the middle of whatever test runs.
        try await settings("Update") { it in try await it.set("Disable Update Checks", true) }
    }

    /// The notice of macOS about the login item stays, also after a restart, and lies over the search in the rules. Answered, it goes away and opens System Settings.
    private func closeNotice() async throws {
        let notice = vm.element(.group, containing: "Login Item Added"), settings = vm.app(id: "com.apple.systempreferences")
        try await notice.press(within: 30)
        try await settings.window().expect(.exists, within: 30)
        try await settings.kill()
        try await notice.expect(.gone)
    }

    /// LuLu remembers for the next alerts that the details were open. Opened only then, the window goes over the lower edge of the screen (BUG-01).
    /// At its first alert for a local address macOS asks whether LuLu may look for devices; asked once, it does not come over the alerts of the tests.
    func settleFirstAlert() async throws {
        let server = try await Server.start(vm: vm)
        let request = try await Program.copy(of: "/usr/bin/curl", vm: vm).ask(server.url)
        try await refuseLocalNetwork()
        let alert = try await alert(for: request)
        try await alert.showOptions()
        try await alert.block()
    }

    func refuseLocalNetwork() async throws {
        let question = vm.dialog(containing: "find devices on local networks")
        try await question.button(containing: "Don").click(within: 30)
        try await question.expect(.gone)
    }

    // MARK: Menu and dialogs

    func choose(_ items: String...) async throws {
        try await open(icon, with: items[0])
        // An open menu belongs to no window of the application.
        for item in items { try await vm.menuItem(item).click() }
    }

    /// Opens a menu that has this item. LuLu can lose the first click: its greeting at the icon takes it, or the list of rules is just being built anew.
    func open(_ button: Element, with item: String) async throws {
        try await button.click()
        do { try await vm.menuItem(item).expect(.exists, within: 4) } catch is VMTestError {
            try await button.click()
            try await vm.menuItem(item).expect(.exists)
        }
    }

    func dialog(_ text: String) -> Element { vm.dialog(containing: text) }

    /// Waits for the dialog with this text and presses its button.
    func answer(_ text: String, _ button: String = "OK", within: Double = 15) async throws {
        try await dialog(text).button(button).click(within: within)
        try await dialog(text).expect(.gone)
    }

    // MARK: Alerts

    /// The alert for this request, ready to be answered.
    func alert(for request: Request) async throws -> Alert {
        let window = app.window(id: "Alert")
        do { try await window.text(request.program.name).expect(.exists, within: 20) } catch {
            if try await request.outcome(within: 0) == .passed {
                throw Failure("BUG-07: LuLu allowed \(request.program.name) by itself, without an alert, as if the program had been installed before. The rule is in \"3rd-party Rules\".")
            }
            throw error
        }
        // The first click on a window behind others may only bring it forward, so it goes where nothing happens.
        try await window.text(request.program.name).click()
        return Alert(vm: vm, window: window)
    }

    func expectNoAlert(for time: Double = 1) async throws { try await app.window(id: "Alert").never(.exists, for: time) }

    /// Blocks once whatever the program asks for: a name with several addresses asks for each.
    func refuse(_ request: Request) async throws {
        repeat { try await alert(for: request).block(lasts: .once) } while try await request.outcome(within: 3) == nil
    }

    // MARK: Windows

    /// Opens the rules, and closes them after `body`.
    @discardableResult
    func rules<T>(_ body: (RulesWindow) async throws -> T) async throws -> T {
        try await choose("Rules", "Show...")
        let window = app.window(id: "Rules")
        try await window.expect(.exists)
        return try await closing(window) { try await body(RulesWindow(lulu: self, window: window)) }
    }

    /// Opens the settings at a tab, and closes them after `body`.
    @discardableResult
    func settings<T>(_ tab: String, _ body: (SettingsWindow) async throws -> T) async throws -> T {
        try await choose("Settings...")
        let window = app.window(containing: "Settings")
        try await window.button(tab).click()
        return try await closing(window) { try await body(SettingsWindow(lulu: self, window: window)) }
    }

    private func closing<T>(_ window: Element, _ body: () async throws -> T) async throws -> T {
        let result = try await body()
        try await app.expect(.active)
        try await vm.keys("cmd+w")
        try await window.expect(.gone)
        return result
    }
}
