import Testing
import ViyTest

struct SettingsWindow: Sendable {
    enum List: Int { case allow, block
        var title: String { self == .allow ? "Allow List:" : "Block List:" }
    }

    let lulu: LuLu
    let window: Element

    func show(_ tab: String) async throws { try await window.button(tab).click() }

    /// The boxes have no names, only texts beside them.
    func set(_ title: String, _ on: Bool) async throws {
        let box = window.checkBox(title)
        if try await box.info().isOn != on { try await box.click() }
        try await box.expect(.value(ElementValue(on)))
    }

    func blockMode(_ on: Bool) async throws {
        let box = window.checkBox("Block Mode")
        guard try await box.info().isOn != on else { return }
        try await box.click()
        if on { try await lulu.answer("Outgoing traffic will now be blocked.") }
        try await box.expect(.value(ElementValue(on)))
    }

    /// What happens without an alert: `connections` is Allowed or Blocked, `rules` No or Yes.
    func passiveMode(connections: String, rules: String) async throws {
        for (n, choice) in [connections, rules].enumerated() {
            let list = window.popUpButton()[n]
            if try await list.info().text != choice {
                try await list.click()
                try await lulu.vm.menuItem(choice).click()
                try await list.expect(.value(ElementValue(choice)))
            }
        }
        try await set("Passive Mode", true)
    }

    /// LuLu takes the path with Return.
    func use(_ list: List, _ path: String) async throws {
        try await set(list.title, true)
        try await window.textField()[list.rawValue].type(path)
        try await lulu.vm.keys("return")
    }

    // MARK: Profiles

    var profiles: Element { window.element(.table).element(.row) }
    /// The profile of LuLu stands in the titles of its windows.
    func expectProfile(_ name: String) async throws { try await lulu.app.window(containing: "Current Profile: \(name)").expect(.exists) }

    /// Through all the pages, with what a new user has.
    func addProfile(_ name: String) async throws {
        try await window.button("Add Profile").click()
        let sheet = window.window()
        try await sheet.textField().type(name)
        try await sheet.button("Next").click()
        for title in ["Allow Apple Programs", "Allow Already Installed Programs", "Allow DNS Traffic", "Allow Localhost Traffic"] {
            try await sheet.checkBox(title).click()
            try await sheet.checkBox(title).expect(.value(1))
        }
        try await sheet.button("Next").click()
        try await sheet.checkBox("Passive Mode").expect(.value(0))
        try await sheet.button("Next").click()
        try await sheet.checkBox("Allow List:").expect(.value(0))
        try await sheet.button("Next").click()
        try await sheet.button("Add Profile").click()
        try await lulu.answer("New profile '\(name)' saved and activated.")
        try await expectProfile(name)
    }

    /// Default is the first in the list and the only one that stays.
    func deleteProfile(_ name: String, row: Int = 1) async throws {
        try await profiles[row].text(name).expect(.exists)
        try await profiles[row].button().click()
        try await lulu.answer("Delete profile: '\(name)'?", "Ok")
        try await window.element(.table).text(name).expect(.gone)
    }
}
