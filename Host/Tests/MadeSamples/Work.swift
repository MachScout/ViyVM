import Foundation
import Testing
import ViyTest

/// Made by `viy make-test` on 2025-12-25 from what an agent did in the VM test-1 (macOS 15.6.1).
/// It takes files of this Mac; elsewhere their paths may be others.
@Suite(.vm(.fromEnvironment(default: "sequoia"))) struct ProbeTests {
    let vm = VM.current

    @Test func savesAName() async throws {
        try await vm.install(URL.homeDirectory.appending(path: "Downloads/Probe.app"))

        let probe = try await vm.launch("Probe")
        let window = probe.window(id: "main")
        try await window.textField(id: "name").type("Olena")
        try await window.checkBox("Remember me").click()
        try await window.button(id: "save").click()
        try await vm.keys("cmd+s")
        try await vm.chooseFile("~/Documents/olena.txt")

        try await window.text(id: "status").expect(.value("saved Olena, remembered"))
        try await vm.expect(run: "cat ~/Documents/olena.txt", output: "Olena")
    }
}
