import Foundation
import Testing
import ViyImageBuilder
import ViyCore
import ViyProtocol
@testable import ViyVMApp

/// The model of the main window with a real VM. Runs only with VIY_LIVE=<image>, VIY_HOME and VIY_PROGRAMS.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["VIY_LIVE"] != nil, "makes real VMs: set VIY_LIVE to an image")) @MainActor struct LiveTests {
    @Test(.timeLimit(.minutes(3))) func aVMFromBirthToDeath() async throws {
        let image = ProcessInfo.processInfo.environment["VIY_LIVE"]!, name = "test-app", copy = "test-app-copy", made = "test-app-image"
        let home = Home.current(), m = Machines()
        let watching = Task { await m.watch() }
        defer { watching.cancel() }
        func row(_ n: String = name) -> Machine? { m.list.first { $0.name == n } }
        func until(_ what: String, _ seconds: Double, _ check: () -> Bool) async throws -> Double {
            let began = ContinuousClock.now
            while !check() {
                let t = began.duration(to: .now) / .seconds(1)
                try #require(t < seconds, "\(what): not in \(seconds) s; \(String(describing: row())) \(m.problem?.text ?? "")")
                try await Task.sleep(for: .milliseconds(50))
            }
            return began.duration(to: .now) / .seconds(1)
        }
        for n in [name, copy] where home.names(.vms).contains(n) { try home.delete(.vms, n) }
        if home.names(.images).contains(made) { try home.delete(.images, made) }

        #expect(await m.create(name, from: image, start: true))
        _ = try await until("ready", 60) { row()?.state == .guestReady }
        #expect(row()?.os != nil && row()?.udid != nil && row()?.main == .show)
        #expect(await m.details(name)?.guest["session"] != nil)
        #expect(await m.updateTools(name))
        _ = try await until("ready after the update", 20) { row()?.state == .guestReady }

        // What others do shows up within two seconds.
        await m.stop(name)
        #expect(m.stubborn == nil)
        _ = try await until("stopped", 3) { row()?.state == .stopped }
        try await blocking { try home.start(name, executable: Programs.viy, network: true) }
        let seen = try await until("started by somebody else", 2) { row()?.runs == true }
        print("seen after \(seen) s")
        _ = try await until("network control", 10) { row()?.network == NetworkRules() }
        await m.setNetwork(name) { $0.offline = true }
        _ = try await until("offline", 3) { row()?.network?.offline == true }
        await m.stop(name, force: true)
        _ = try await until("stopped again", 3) { row()?.state == .stopped }

        #expect(await m.create(copy, from: name, start: false))
        #expect(await m.makeImage(made, from: name))
        await m.refresh()
        #expect(row(copy) != nil && m.images.contains { $0.name == made && $0.os == row()?.os && $0.udid == row()?.udid })
        await m.delete(.vms, name); await m.delete(.vms, copy); await m.delete(.images, made); await m.refresh()
        #expect(row() == nil && row(copy) == nil && !m.images.contains { $0.name == made } && m.problem == nil)
        #expect(!(await m.create("bad name", from: image, start: false)) && m.problem != nil)
    }

    /// Installs for a moment only. Never with the person's Keychain, so it also needs VIY_TEST_CREDENTIALS.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VIY_TEST_CREDENTIALS"] != nil, "never with the Keychain of a person: set VIY_TEST_CREDENTIALS to a file"), .timeLimit(.minutes(2)))
    func aBuildIsStartedStoppedAndGivenUp() async throws {
        let m = Machines(), name = "test-app-build", home = Home.current()
        func build() -> BuildItem? { m.builds.first { $0.name == name } }
        func until(_ what: String, _ seconds: Double, _ check: () -> Bool) async throws {
            let end = Date().addingTimeInterval(seconds)
            while !check() { try #require(Date() < end, "\(what): \(String(describing: build()))"); try await Task.sleep(for: .milliseconds(200)); await m.refresh() }
        }
        var w = BuildWishes(); w.source = .release("13.6")
        #expect(!(await m.build(name, w.arguments)) && m.problem != nil, "without the license")
        m.problem = nil; w.license = true
        #expect(await m.build(name, w.arguments), "\(m.problem?.text ?? "")")
        // Its process is no child that ends with the application: it leads a session of its own.
        let pid = try #require(home.builds().first { $0.name == name }?.record.pid)
        #expect(getsid(pid) == pid)
        try await until("installing", 60) { build()?.runs == true && build()?.stage == .install }
        await m.stopBuild(name); await m.refresh()
        #expect(build()?.runs == false && build()?.stage == .install && m.problem == nil)
        await m.discardBuild(name); await m.refresh()
        #expect(build() == nil && m.problem == nil && !FileManager.default.fileExists(atPath: home.buildsFolder.appending(path: name).path))
    }

    /// The way of the form for a clean macOS: its row is there from the beginning, and an interrupted installation goes on.
    @Test(.timeLimit(.minutes(3))) func aCleanMachineIsInTheListWhileItIsMade() async throws {
        let m = Machines(), name = "test-app-clean", home = Home.current()
        func row() -> Machine? { m.list.first { $0.name == name } }
        func until(_ what: String, _ seconds: Double, _ check: () -> Bool) async throws {
            let end = Date().addingTimeInterval(seconds)
            while !check() { try #require(Date() < end, "\(what): \(String(describing: row()))"); try await Task.sleep(for: .milliseconds(200)); await m.refresh() }
        }
        var w = BuildWishes(); w.source = .release("13.6"); w.license = true; w.model = .v2
        #expect(!(await m.build(name, w.machineArguments, machine: true)) && m.problem?.text.contains("v1") == true)
        m.problem = nil; w.model = .v1
        #expect(await m.build(name, w.machineArguments, machine: true), "\(m.problem?.text ?? "")")
        try await until("installing", 60) { row()?.build?.stage == .install && row()?.build?.runs == true }
        #expect(row()?.trouble == .making && row()?.isStill == false && home.builds().first { $0.name == name }?.record.options.identity?.udid != nil)
        await m.stopBuild(name); await m.refresh()
        #expect(row()?.build?.runs == false && row()?.stateText == tr("Not finished"), "\(m.problem?.text ?? "") \(String(describing: row()))")
        #expect(await m.build(name, ["--continue"], machine: true))
        try await until("installing again", 60) { row()?.build?.runs == true && row()?.build?.progress ?? 0 > 0 }
        await m.stopBuild(name); await m.discardBuild(name); await m.refresh()
        #expect(row() == nil && m.problem == nil && !home.names(.vms).contains(name))
    }
}
