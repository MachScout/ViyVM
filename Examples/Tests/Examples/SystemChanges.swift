import Testing
import ViyTest

/// What an installation leaves in the system, and that a removal takes all of it away again.
@Suite(.vm(.fromEnvironment(default: "sequoia"))) struct InstallationOfProbe {
    let vm = VM.current

    @Test func comesAndGoesAsAWhole() async throws {
        let clean = try await vm.markSystem()
        try await vm.install(ProbeApp.bundle)
        try await vm.launch(ProbeApp.id)
        // Its settings and caches may come when it runs for the first time.
        let own: [SystemExpectation] = [.any(.files, "*/\(ProbeApp.id)*")]
        try await vm.expectSystem(since: clean, .added(.files, "/Applications/Probe.app"), nothingElse: true, allowing: own)
        let changes = try await vm.systemChanges(since: clean)
        #expect(changes[.daemons].isEmpty && changes[.ports].isEmpty)

        try await vm.app(id: ProbeApp.id).kill()
        try await vm.run("rm -rf /Applications/Probe.app ~/Library/{Preferences,Caches,HTTPStorages,'Saved Application State'}/\(ProbeApp.id)*")
        try await vm.expectNothingLeft(since: clean)
    }
}
