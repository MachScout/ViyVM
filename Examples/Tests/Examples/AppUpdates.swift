import Foundation
import Testing
import ViyTest

/// Versions of Probe, built by `Examples/build-probe.sh --releases`.
enum ProbeReleases {
    static let built = ProbeApp.bundle.deletingLastPathComponent()
    /// 1.0 in a .zip, 1.5 in a .dmg, 1.9 in a .pkg.
    static let older = built.appending(path: "releases")
    static let new = built.appending(path: "new/Probe.app"), package = built.appending(path: "new/Probe-2.0.pkg")
    /// Signed otherwise, and it forgets a setting.
    static let bad = built.appending(path: "new/bad/Probe.app")
}

/// Each test begins on a machine where Probe has never been.
@Suite(.vm(.fromEnvironment(default: "sequoia"), fresh: .eachTest)) struct AppUpdates {
    let vm = VM.current
    private func notes() async throws -> Element { try await vm.launch(ProbeApp.id, arguments: ["--notes"]).window(id: "notes") }

    /// Uses a version as a person does: one setting and one document.
    private func use(_ version: String) async throws {
        let window = try await notes()
        try await window.element(id: "version").expect(.value(ElementValue(version)))
        try await window.checkBox(id: "sounds").click()
        try await window.textField(id: "note").type("Written long ago")
        try await window.button(id: "save").click()
        try await window.element(id: "saved").expect(.value("saved"))
    }

    @Test(arguments: try AppVersions(in: ProbeReleases.older).last(3)) func settingsAndDocumentsStay(from old: AppVersion) async throws {
        try await vm.install(old)
        try await use(old.version)

        let update = try await vm.update(old, to: ProbeReleases.new, keeping: ["~/probe-note.txt"])
        #expect(update.version == "2.0" && update.keepsPermissions)

        let window = try await notes()
        try await window.element(id: "version").expect(.value("2.0"))
        try await window.checkBox(id: "sounds").expect(.value(true))
        try await window.textField(id: "note").expect(.value("Written long ago"))
        try await update.expectDataKept()
        try await update.expectNothingOld()
    }

    @Test func aPackageUpdatesToo() async throws {
        let old = try AppVersions(in: ProbeReleases.older).newest
        try await vm.install(old)
        try await use(old.version)
        let update = try await vm.update(old, to: ProbeReleases.package, keeping: ["~/probe-note.txt"])
        #expect(update.version == "2.0")
        // An installer does not quit the old version, and starting the application would only bring that one to the front.
        #expect(try await update.oldParts().count == 1)
        try await update.app.kill()
        try await notes().element(id: "version").expect(.value("2.0"))
        try await update.expectDataKept()
        try await update.expectNothingOld()
    }

    /// The permission is given to the old version, and the new one is asked whether it has it.
    @Test func permissionsStay() async throws {
        let old = try AppVersions(in: ProbeReleases.older).oldest
        try await vm.install(old)
        try await vm.grant(.fullDiskAccess, to: old.id)
        try await vm.launch(old.id).element(id: "disk").expect(.value("full disk access"))
        #expect(try await vm.update(old, to: ProbeReleases.new).keepsPermissions)
        try await vm.launch(old.id).element(id: "disk").expect(.value("full disk access"))
    }

    /// What a bad update looks like. The library says beforehand what the application then finds.
    @Test func aBadUpdateIsSeen() async throws {
        let old = try AppVersions(in: ProbeReleases.older).oldest
        try await vm.install(old)
        try await vm.grant(.fullDiskAccess, to: old.id)
        try await use(old.version)
        let update = try await vm.update(old, to: ProbeReleases.bad)
        #expect(!update.keepsPermissions)
        try await vm.launch(old.id).element(id: "disk").expect(.value("no full disk access"))

        try await vm.app(id: old.id).kill()
        try await notes().checkBox(id: "sounds").expect(.value(false))
        #expect(try await update.changes().map(\.description).contains("the setting sounds is gone"))
        await #expect(throws: VMTestError.self) { try await update.expectDataKept() }
    }

    @Test func theOldOneThatRunsOnIsSeen() async throws {
        let old = try AppVersions(in: ProbeReleases.older).oldest
        try await vm.install(old)
        _ = try await notes()
        let update = try await vm.update(old, to: ProbeReleases.new, by: .replacing(whileRunning: true))
        #expect(try await update.oldParts().count == 1)
        try await update.app.kill()
        try await update.expectNothingOld()
    }

    /// Any application with Sparkle 2, in English, with the archive of a newer version and `sparkle:edSignature` from its feed.
    @Test(.enabled(if: SparkleApp.given != nil)) func updatesItselfWithSparkle() async throws {
        let (old, new, signature) = try #require(SparkleApp.given)
        let before = try AppVersion(old), after = try AppVersion(new)
        try await vm.install(before)
        let update = try await vm.update(before, to: after, by: .sparkle(signature: signature) { app in
            try await app.menuBar.menuItem(containing: "Check for Updates").press()
            try await app.button("Install Update").click(within: 60)
            try await app.button("Install and Relaunch").click(within: 120)
        })
        #expect(update.version == after.version && update.keepsPermissions)
        try await update.app.expect(.running, within: 60)
        try await update.expectNothingOld(within: 60)
    }
}

enum SparkleApp {
    /// SPARKLE_OLD and SPARKLE_NEW are files, SPARKLE_SIGNATURE belongs to the second.
    static var given: (old: URL, new: URL, signature: String)? {
        let e = ProcessInfo.processInfo.environment
        guard let old = e["SPARKLE_OLD"], let new = e["SPARKLE_NEW"], let signature = e["SPARKLE_SIGNATURE"] else { return nil }
        return (URL(filePath: old), URL(filePath: new), signature)
    }
}
