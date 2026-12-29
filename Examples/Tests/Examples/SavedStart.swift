import Foundation
import Testing
import ViyTest

/// Every test gets a new machine, with Probe installed, and none waits for macOS to boot. The first run saves the desktop, which takes about a
/// minute; the output says how long each machine took.
@Suite(.vm(ProbeApp.installed, fresh: .eachTest, network: true, start: .saved)) struct SavedStart {
    let vm = VM.current

    /// What one test leaves behind, the next one does not find.
    @Test(arguments: 1...3) func beginsClean(round: Int) async throws {
        #expect(try await vm.run("test -e ~/left-behind").status != 0)
        try await vm.run("touch ~/left-behind")
        let window = try await vm.launch(ProbeApp.id).window(id: "main")
        try await window.group(id: "form").textField(id: "name").type("Round \(round)")
    }

    /// The desktop may have been saved days ago; the machine has the time of today and a network.
    @Test func livesToday() async throws {
        let late = Date().timeIntervalSince1970 - (Double(try await vm.run("date +%s").output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
        #expect(abs(late) < 3)
        #expect(try await vm.run("curl -sS -m 20 -o /dev/null https://example.com").status == 0)
    }
}
