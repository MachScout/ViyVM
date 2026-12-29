import Foundation
import Testing
@testable import ViyCore
import ViyProtocol

@Suite struct ReadyImageTests {
    let t = TestHome()

    @Test func theKeyChangesWithEverythingAStateRestsOn() throws {
        let image = try t.add(.images, "a")
        func key(_ b: VMBundle? = nil, net: Bool = false, on conditions: [String] = [], version: String = "1", mac: String = "m") throws -> String { try ReadyMark.key(of: b ?? image, network: net, conditions: conditions, version: version, mac: mac) }
        func with(_ change: (inout VMBundle) -> Void) -> VMBundle { var b = image; change(&b); return b }
        let first = try key()
        #expect(try key() == first && key(VMBundle(url: image.url)) == first)
        let others = [
            try key(net: true), try key(on: ["uk"]), try key(on: ["uk", "dark"]), try key(on: ["ukdark"]), try key(version: "2"), try key(mac: "n"),
            try key(with { $0.config.memorySize = 4 << 30 }), try key(with { $0.config.cpuCount = 2 }), try key(with { $0.config.display = (1000, 700) }),
            try key(with { $0.meta.extras = VMExtras(); $0.meta.extras!.sound = true }), try key(with { $0.meta.toolsVersion = "9" }), try key(with { $0.meta.macAccount = "x" }),
        ]
        #expect(Set(others + [first]).count == others.count + 1)

        // The same bytes and the same time in a new file: the image was made again.
        let when = try FileManager.default.attributesOfItem(atPath: image.disk.path)[.modificationDate] as! Date
        let new = image.url.appending(path: "new")
        try FileManager.default.copyItem(at: image.disk, to: new)
        try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: new.path)
        _ = try FileManager.default.replaceItemAt(image.disk, withItemAt: new)
        #expect(try key() != first)
    }

    /// The build in it is not empty, and the number of the Mac is not all zeros.
    @Test func thisMacIsKnown() {
        let parts = ReadyMark.thisMac.split(separator: "/")
        #expect(parts.count == 2 && parts[0].split(separator: ",").count > 4 && Set(parts[1].split(separator: ",")).count > 1)
    }

    private func ready(_ name: String, of image: String = "a", use: String = "", key: String = "k", tests: Bool = true, usedAt: Date = Date(), state: Bool = true) throws {
        var b = try t.add(.images, name)
        b.meta.ready = ReadyMark(image: image, use: use, key: key, tests: tests, usedAt: usedAt); try b.save()
        if state { try Data("memory".utf8).write(to: b.savedState) }
    }

    @Test func oldReadyImagesOfTestsGoAndOthersStay() throws {
        let long = Date(timeIntervalSinceNow: -15 * 86400)
        try t.add(.images, "a"); try t.add(.images, "b")
        try ready("fits"); try ready("old", key: "j"); try ready("other-use", use: "network control"); try ready("other-image", of: "b", usedAt: long)
        try ready("orphan", of: "gone"); try ready("of-a-person", of: "gone", tests: false, usedAt: long); try ready("same-as-person", key: "j", tests: false)
        let r = t.home.readyImages(for: ReadyMark(image: "a", use: "", key: "k", tests: true))
        #expect(r.fits == "fits")
        #expect(r.gone.map { "\($0.name) \($0.why)" } == ["old is out of date", "orphan was made from gone, which is no longer there", "other-image was not used for 14 days"])
    }

    @Test func withoutItsStateAnImageIsNotReady() throws {
        try t.add(.images, "a"); try ready("r", state: false)
        let r = t.home.readyImages(for: ReadyMark(image: "a", use: "", key: "k", tests: true))
        #expect(r.fits == nil && r.gone.map(\.name) == ["r"])
    }

    @Test func useIsRemembered() throws {
        let before = Date(timeIntervalSinceNow: -86400)
        try t.add(.images, "a"); try ready("r", usedAt: before)
        t.home.markUsed("r"); t.home.markUsed("a"); t.home.markUsed("none")
        #expect(try t.home.open(.images, "r").meta.ready!.usedAt.timeIntervalSince(before) > 80000)
        #expect(try t.home.open(.images, "a").meta.ready == nil && t.home.open(.images, "r").savedAt != nil)
    }

    @Test func theMarkBelongsToTheImageAndNotToItsCopies() throws {
        let vm = try t.add(.vms, "vm"), mark = ReadyMark(image: "a", use: "", key: "k", usedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try Data("memory".utf8).write(to: vm.savedState)
        let image = try t.home.makeImage("vm", name: "a-ready", ready: mark), copy = try t.home.clone("a-ready", to: "work")
        #expect(image.meta.ready == mark && image.meta.origin == "a" && image.savedAt != nil)
        #expect(copy.meta.ready == nil && copy.savedAt != nil && copy.config.macAddress == image.config.macAddress && copy.config.machineIdentifier == image.config.machineIdentifier)
    }

    // MARK: At rest

    @Test func topTellsHowMuchIsIdle() {
        // Of macOS 27.4; the first look is about the time since the boot.
        let top = """
        Processes: 938 total, 4 running, 934 sleeping, 4646 threads 
        Load Avg: 8.86, 11.64, 12.95 
        CPU usage: 16.69% user, 14.45% sys, 68.84% idle 
        SharedLibs: 1042M resident, 144M data, 650M linkedit.

        Processes: 938 total, 5 running, 933 sleeping, 4652 threads 
        CPU usage: 16.13% user, 7.28% sys, 76.58% idle 
        SharedLibs: 1042M resident, 144M data, 650M linkedit.
        """
        #expect(Calm.idle(top) == 76.58)
        #expect(Calm.idle("CPU usage: 0.0% user, 0.0% sys, 100% idle") == 100)
        #expect(Calm.idle("top: failed") == nil)
        // An image waits for Spotlight too, and what can't be read is no rest.
        let quiet = "CPU usage: 1.0% user, 2.0% sys, 97.0% idle"
        #expect(Calm.isAtRest(spotlightAndTop: "0.3\n\(quiet)") && !Calm.isAtRest(spotlightAndTop: "12.5\n\(quiet)") && !Calm.isAtRest(spotlightAndTop: "0\n\(top)"))
        #expect(!Calm.isAtRest(spotlightAndTop: quiet) && !Calm.isAtRest(spotlightAndTop: "") && !Calm.isAtRest(spotlightAndTop: "0\ntop: failed"))
    }

    @Test func calmIsTwoLooksInARow() {
        var looks: [Double?] = [95, 40, nil, 91, 92, 0], seen = 0
        #expect(Calm.wait { seen += 1; return looks.removeFirst() })
        #expect(seen == 5)
        #expect(!Calm.wait(limit: 0.05) { usleep(10_000); return 50 })
        #expect(!Calm.wait(limit: 0.05) { usleep(10_000); return nil })
    }

    // MARK: Going on

    /// A runner of perl: it holds the lock, says `states` one after another, and then stays or ends.
    private func runner(_ states: [String], stays: Bool) throws -> URL {
        let file = t.home.url.appending(path: "runner"), folder = t.home.folder(.vms).appending(path: "vm").path
        let says = states.map { "open(my $f, '>', '\(folder)/run.new'); print $f '{\"pid\":1,\"state\":\"\($0)\"}'; close $f; rename '\(folder)/run.new', '\(folder)/run.json'; select(undef, undef, undef, 0.2);" }.joined(separator: "\n")
        try "#!/usr/bin/perl\nopen(my $l, '>>', '\(folder)/lock'); flock($l, 2);\n\(says)\n\(stays ? "sleep 3;" : "")\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    @Test func goingOnEndsWithTheGuestToolsOrWithoutThem() throws {
        try t.add(.vms, "vm")
        try t.home.goOn("vm", executable: runner(["starting", "running", "guest_ready"], stays: false), patience: 5)
        usleep(500_000)
        #expect(code { try t.home.goOn("vm", executable: runner(["running"], stays: true), patience: 0.5) } == .guestNotConnected)
    }

    @Test func aRunnerThatEndsIsNotWaitedFor() throws {
        try t.add(.vms, "vm")
        let began = Date()
        #expect(code { try t.home.goOn("vm", executable: runner(["running"], stays: false), patience: 20) } == .vmFailed)
        #expect(Date().timeIntervalSince(began) < 10)
    }
}
