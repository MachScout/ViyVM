import Foundation
import Testing
import ViyTest

/// An application of our own, built by Examples/build-probe.sh.
/// Apart from the suites: an attribute of a type cannot name that same type.
enum ProbeApp {
    static let id = "com.machscout.viyvm.probe"
    static let bundle = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: ".build/Probe.app")
    /// Installed once for all tests; anew only when the application or the image changed.
    static let installed = VMImage.fromEnvironment(default: "sequoia").prepared("probe", inputs: [bundle]) { vm in try await vm.install(bundle) }
}

/// Every part of Probe that matters has an accessibilityIdentifier, so the tests know no titles.
@Suite(.vm(ProbeApp.installed, network: true)) struct Probe {
    let vm = VM.current
    private func launch() async throws -> Element { try await vm.launch(ProbeApp.id).window(id: "main") }

    @Test func savesWhatWasEntered() async throws {
        let window = try await launch(), form = window.group(id: "form")
        try await form.button(id: "save").expect(.disabled)
        try await form.textField(id: "name").type("Olena")
        try await form.checkBox(id: "remember").click()
        try await form.checkBox(id: "remember").expect(.value(1))
        try await form.button(id: "save").click()
        try await form.element(id: "status").expect(.value("saved Olena, remembered"))
        try await vm.screenshot("saved", of: window)
    }

    @Test func waitsForWhatComesLater() async throws {
        let window = try await launch()
        try await window.button(id: "later").click()
        try await window.element(id: "status").never(.value("saved later"), for: 1)
        try await window.element(id: "status").expect(.value("saved later"))
    }

    /// The question comes from macOS, not from Probe, and its buttons are called otherwise in every version.
    @Test func desktopIsReadAfterThePersonAllows() async throws {
        let window = try await launch()
        try await window.button(id: "desktop").click()
        try await vm.dialog(containing: "would like to access files").button(vm.os >= .v(14) ? "Allow" : "OK").click(within: 30)
        try await window.element(id: "files").expect(.value("read"))
    }
}

/// Permissions change the whole machine, so these have their own.
@Suite(.vm(ProbeApp.installed)) struct Permissions {
    let vm = VM.current

    private func expect(_ element: String, _ value: ElementValue) async throws {
        try await vm.app(id: ProbeApp.id).kill()
        try await vm.launch(ProbeApp.id).element(id: element).expect(.value(value))
    }

    @Test func fullDiskAccess() async throws {
        try await expect("disk", "no full disk access")
        try await vm.grant(.fullDiskAccess, to: ProbeApp.id)
        try await expect("disk", "full disk access")
        try await vm.revoke(.fullDiskAccess, from: ProbeApp.id)
        try await expect("disk", "no full disk access")
    }

    @Test func accessibility() async throws {
        try await expect("accessibility", "not granted")
        try await vm.grant(.accessibility, to: ProbeApp.id)
        try await expect("accessibility", "granted")
        try await vm.revoke(.accessibility, from: ProbeApp.id)
        try await expect("accessibility", "not granted")
    }

    @Test(.macOS(27...)) func onlyNewSystemsHaveTheOverride() async throws {
        try await vm.run("open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'")
        try await vm.app(id: "com.apple.systempreferences").window(id: "Main").text("System & App Protection Override").first.expect(.exists, within: 30)
    }
}
