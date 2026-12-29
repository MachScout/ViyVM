import Testing
import ViyTest

/// The question of LuLu about a new connection.
struct Alert: Sendable {
    enum Scope: String { case process = "Process", kids = "Process + Kids", endpoint = "Remote Endpoint" }
    enum Lasts { case always, process, once, expires(hours: String, minutes: String) }

    let vm: VM
    let window: Element

    /// What it is about: `is connecting to example.com`.
    var target: Element { window.element(.textArea, where: { $0.text?.hasPrefix("is connecting to ") == true }) }
    private var triangle: Element { window.element("DisclosureTriangle") }
    var signing: Element { window.checkBox()[0] }
    var ancestors: Element { window.checkBox()[1] }
    var virusTotal: Element { window.checkBox()[2] }

    func showOptions(_ on: Bool = true) async throws {
        if try await triangle.info().isOn != on { try await triangle.click() }
        try await triangle.expect(.value(ElementValue(on)))
    }

    func allow(_ scope: Scope = .process, lasts: Lasts = .always) async throws { try await answer("Allow", scope, lasts) }
    func block(_ scope: Scope = .process, lasts: Lasts = .always) async throws { try await answer("Block", scope, lasts) }

    private func answer(_ button: String, _ scope: Scope, _ lasts: Lasts) async throws {
        // By its ref: the next question of the same program looks the same.
        let pressed = try await window.info().ref
        try await set(scope, lasts)
        try await window.button(button).click()
        try await vm.app(id: LuLuApp.id).element(.window, where: { $0.ref == pressed }).expect(.gone)
    }

    /// Both are remembered from the alert before, so both are always chosen.
    func set(_ scope: Scope, _ lasts: Lasts) async throws {
        // Closed, the options mean Process and Always.
        if scope == .process, case .always = lasts, try await triangle.info().isOn == false { return }
        try await showOptions()
        let choice = window.popUpButton()
        if try await choice.info().text != scope.rawValue {
            try await choice.click()
            try await vm.menuItem(scope.rawValue).click()
            try await choice.expect(.value(ElementValue(scope.rawValue)))
        }
        let button = switch lasts { case .always: "Always"; case .process: "Process lifetime"; case .once: "Once"; case .expires: "Expires in:" }
        try await window.radioButton(button).click()
        try await window.radioButton(button).expect(.value(1))
        guard case .expires(let hours, let minutes) = lasts else { return }
        if !hours.isEmpty { try await window.textField("HH").type(hours) }
        if !minutes.isEmpty { try await window.textField("mm").type(minutes) }
    }
}
