import Testing
import ViyTest

/// One machine for everything inside. After a failure the next test gets a new one: LuLu may still hold a question or a mode.
@Suite(.needsLuLu, .vm(LuLuApp.ready, afterFailure: .newMachine)) struct Firewall {}

/// On a machine that has never seen LuLu.
@Suite(.needsLuLu, .vm(LuLuApp.base)) struct FirstRun {
    @Test("TC-01: set up, with the permissions for the extension and the filter")
    func setUp() async throws {
        let lulu = LuLu()
        try await lulu.firstRun()
        #expect(try await lulu.vm.sh("systemextensionsctl list").contains(/com\.objective-see\.lulu\.extension.*\[activated enabled\]/))
        try await lulu.choose("Settings...")
        try await lulu.app.window(containing: "Current Profile: Default").expect(.exists)
        // The proof that it filters.
        let curl = try await Program.curl(), request = try await curl.ask(Server.start().url)
        try await lulu.refuseLocalNetwork()
        try await lulu.alert(for: request).block()
        #expect(try await request.outcome() == .refused)
    }
}

/// On a machine that was shut down after a rule and a setting were made.
@Suite(.needsLuLu, .vm(LuLuApp.kept)) struct Restarted {
    @Test("TC-43: rules and settings outlive a restart, and LuLu starts by itself")
    func restart() async throws {
        let lulu = LuLu()
        try await lulu.icon.expect(.exists, within: 60)
        let server = try await Server.start(), old = Program(Shared.file(LuLuApp.keptProgram)), new = try await Program.curl()
        #expect(try await old.get(server.url) == .refused)
        try await lulu.settings("Mode") { mode in try await mode.window.checkBox("No VirusTotal Mode").expect(.value(1)) }

        let request = try await new.ask(server.url)
        try await lulu.alert(for: request).block()
        #expect(try await request.outcome() == .refused)
    }
}
