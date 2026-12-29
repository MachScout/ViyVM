import Foundation
import Testing
@testable import ViyCore
import ViyProtocol
@testable import ViyTest

private final class Marker {}

/// Tests here, their machines on another Mac: with VIY_MAC.
@Suite struct FarHostTests {
    @Test func theOtherMacDoesTheWork() async throws {
        let far = try StandIn(), mac = far.mac(viy: Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "viy"))
        let support = FileManager.default.temporaryDirectory.appending(path: "viy-near-\(UUID().uuidString.prefix(6))")
        defer { far.remove(); far.forget(mac); try? FileManager.default.removeItem(at: support) }
        try Mac.add(mac, support: support)
        let folder = far.home.folder(.images).appending(path: "img")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for f in ["disk.img", "nvram.bin"] { try Data(f.utf8).write(to: folder.appending(path: f)) }
        var meta = VMMeta(); meta.os = "15.6"
        try VMBundle(url: folder, config: VMConfig(hardwareModel: MachineIdentity.v1Model(), machineIdentifier: MachineIdentity.identifier(ecid: 5), macAddress: MachineIdentity.randomMAC(),
                                                   cpuCount: 4, cpuCountMin: 2, memorySize: 1 << 33, memorySizeMin: 1 << 32), meta: meta).save()

        // No ViyVM.app is looked for on this Mac.
        let environment = ["VIY_MAC": "studio", "VIY_SUPPORT": support.path, "VIY_HOME": support.path, "VIY_APP": "/nowhere"]
        let host = try Host.find(environment)
        #expect(try Host.find(environment).desk === host.desk && host.desk != nil)
        #expect(try VMImage("img").os(host.home, host.desk) == .v(15, 6))
        var lock: TestLock? = try await TestLock.take(host.home, patience: 5, desk: host.desk)
        // Another suite of this process has to wait, and tests that run on that Mac itself too.
        await #expect(throws: VMTestError.self) { try await TestLock.take(host.home, patience: 0.2, desk: host.desk) }
        await #expect(throws: VMTestError.self) { try await TestLock.take(far.home, patience: 0.2) }
        lock = nil
        lock = try await TestLock.take(host.home, patience: 5, desk: host.desk)
        #expect(try await VMImage("img").ready(host, lock!) == "img")
        do { _ = try await VMImage("other").ready(host, lock!); Issue.record("There is no such image") } catch let e as VMTestError { #expect(e.message.contains("on studio. There are: img")) }
        try host.ask(.clone(image: "img", name: "test-1", base: "img"))
        #expect(far.home.names(.vms) == ["test-1"] && host.running().isEmpty)
        try host.remove("test-1")
        #expect(far.home.names(.vms).isEmpty)
        // A lost connection is a new desk for the next test.
        far.cut()
        #expect(throws: ViyError.self) { try host.ask(.images) }
        #expect(try Host.find(environment).images().map(\.name) == ["img"])
        withExtendedLifetime(lock) {}
    }
}
