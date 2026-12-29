import Testing
import ViyTest

/// One machine for everything inside, also for the suites of other files. `VIY_TEST_IMAGE` names another image.
@Suite(.vm(.fromEnvironment(default: "sequoia"), network: true)) struct Desktop {}

extension Desktop {
    @Suite struct TextEdit {
        let vm = VM.current

        /// One empty document, and no panel to open files, which some versions of macOS show first.
        private func newDocument() async throws -> App {
            try await vm.launch("TextEdit", arguments: ["-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO", "-ApplePersistenceIgnoreState", "YES"])
        }

        @Test func savesText() async throws {
            let edit = try await newDocument()
            try await edit.textArea().first.type("Hello from ViyTest")
            try await vm.keys("cmd+s")

            let name = "note-\(Int.random(in: 1000...9999))"
            try await edit.textField(id: "saveAsNameTextField").type(name)
            try await vm.keys("cmd+shift+h")   // the home folder
            try await edit.button(id: "OKButton").click()

            try await edit.button(id: "OKButton").expect(.gone, within: 5)
            try await edit.window(containing: name).expect(.exists, within: 5)
            #expect(try await vm.run("ls ~").output.contains(name))
        }

        @Test func cancelKeepsTheText() async throws {
            let edit = try await newDocument()
            let text = edit.textArea().first
            try await text.type("Not saved")
            try await text.type(" yet", append: true)
            try await vm.keys("cmd+s")
            try await edit.button(id: "CancelButton").click()
            try await edit.button(id: "CancelButton").expect(.gone)
            try await text.expect(.value("Not saved yet"))
        }

        @Test func anyLanguageGoesInThroughAccessibility() async throws {
            let edit = try await newDocument()
            try await edit.textArea().first.set("Grüße, 世界")
            try await edit.textArea().first.expect(.value(containing: "世界"))
        }
    }
}
