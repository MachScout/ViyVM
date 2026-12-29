import Testing
import ViyTest

struct RulesWindow: Sendable {
    enum Action: String { case allow = "Allow", block = "Block" }

    let lulu: LuLu
    let window: Element
    private var vm: VM { lulu.vm }

    var search: Element { window.textField("Filter Rules") }
    /// One for the program and under it one for each of its rules. Only what is on the screen is there, so search first.
    var rows: Element { window.element(.outline).element(.row) }

    func expectRows(_ count: Int) async throws {
        if count > 0 { try await rows[count - 1].expect(.exists) }
        try await rows[count].expect(.gone)
    }

    /// Shows only the rules of one program.
    func find(_ program: Program, rules: Int) async throws {
        try await search.type(program.name)
        try await expectRows(rules == 0 ? 0 : rules + 1)
        if rules > 0 { try await rows[0].text(program.name).expect(.exists) }
    }

    /// One of the views in the list at the top, with the title it puts over the rules.
    func show(_ view: String, title: String) async throws {
        try await lulu.open(window.popUpButton(), with: view)
        try await vm.menuItem(view).click()
        try await window.popUpButton().expect(.value(ElementValue(view)))
        try await window.element(.outline).button(title).expect(.exists)
    }

    /// From the menu at the end of a row.
    func choose(_ item: String, row: Int) async throws {
        try await lulu.open(rows[row].button("list"), with: item)
        try await vm.menuItem(item).click()
    }

    func add(_ program: Program, _ action: Action, address: String? = nil, port: String? = nil) async throws {
        let form = try await newRule()
        try await form.fill(path: program.path, address: address, port: port, action)
        try await form.submit()
        try await form.window.expect(.gone)
    }

    func newRule() async throws -> RuleForm {
        try await window.button("add").click()
        return RuleForm(window: lulu.app.window("Add Rule (for outgoing connections)"), button: "Add")
    }
    func edit(row: Int) async throws -> RuleForm {
        try await choose("Edit Rule", row: row)
        return RuleForm(window: lulu.app.window("Edit Existing Rule"), button: "Update")
    }
}

struct RuleForm: Sendable {
    let window: Element
    let button: String

    /// The path comes last: LuLu enables the button only when that changes, and disables it when typing begins in any other field.
    func fill(path: String, address: String? = nil, port: String? = nil, regex: Bool = false, _ action: RulesWindow.Action = .block) async throws {
        if let address { try await window.textField()[1].type(address) }
        if let port { try await window.textField()[2].type(port) }
        let box = window.checkBox("regex?")
        if try await box.info().isOn != regex { try await box.click() }
        try await window.radioButton(containing: action.rawValue).click()
        try await window.textField()[0].type(path)
    }

    func submit() async throws { try await window.button(button).click() }

    /// Submits what LuLu has to refuse, and gives back all it says. The form stays.
    func refusal(_ lulu: LuLu) async throws -> String {
        try await submit()
        let dialog = lulu.dialog("ERROR:")
        try await dialog.expect(.exists)
        let said = try await dialog.text().all().compactMap(\.text).joined(separator: "\n")
        try await dialog.button("OK").click()
        try await dialog.expect(.gone)
        return said
    }

    func cancel() async throws {
        try await window.button("Cancel").click()
        try await window.expect(.gone)
    }
}
