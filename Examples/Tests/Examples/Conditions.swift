import Testing
import ViyTest

/// A machine in Kyiv, ten seconds before its clocks go to summer time. Every test begins at that moment.
@Suite(.vm(.fromEnvironment(default: "sequoia"), conditions: [.timeZone("Europe/Kyiv"), .time("2027-03-28 02:59:50"), .appearance(.dark)])) struct Conditions {
    let vm = VM.current

    @Test func anHourIsLeftOut() async throws {
        #expect(try await vm.run("date +%H:%M").output == "02:59\n")
        try await Task.sleep(for: .seconds(12))
        #expect(try await vm.run("date +%H:%M").output == "04:00\n")
    }

    @Test func oneApplicationSpeaksAnotherLanguage() async throws {
        let edit = try await vm.launch("com.apple.TextEdit", language: "de", region: "DE", arguments: ["-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO", "-ApplePersistenceIgnoreState", "YES"])
        try await edit.menuBar.element("MenuBarItem", name: "Ablage").expect(.exists)
    }

    @Test func aFullDiskIsNoticed() async throws {
        try await vm.conditions.set(.freeSpace(megabytes: 300))
        let r = try await vm.run("dd if=/dev/zero of=$HOME/big bs=1m count=600 2>&1; rm -f $HOME/big", timeout: 60)
        #expect(r.output.contains("No space left"))
    }

    @Test func whatAnotherTestChangedIsGone() async throws {
        let now = try await vm.conditions.current()
        #expect(now.heldSpace == nil && now.appearance == "dark")
        // macOS 13.6 knows this zone only by its older name.
        #expect(["Europe/Kyiv", "Europe/Kiev"].contains(now.timeZone))
    }
}
