import CryptoKit
import Foundation
import Synchronization
import Testing
import Virtualization
@testable import ViyImageBuilder
import ViyCore
import ViyProtocol

/// Answers requests from memory. What a test wants is found by the host name of its address.
private final class FakeServer: URLProtocol, @unchecked Sendable {
    struct Site { var data: Data, breaksAt: [Int] = [], status: Int? = nil, ranges: [String?] = [], ignoresRange = false }
    static let sites = Mutex<[String: Site]>([:])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let host = request.url!.host()!, range = request.value(forHTTPHeaderField: "Range")
        let site = Self.sites.withLock { all -> Site in all[host]!.ranges.append(range); return all[host]! }
        let from = site.ignoresRange ? 0 : range.flatMap { Int($0.dropFirst(6).dropLast()) } ?? 0
        let end = site.breaksAt.first { $0 > from } ?? site.data.count
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: site.status ?? (from > 0 ? 206 : 200), httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: site.data[from..<end])
        // A moment later, or the session throws away what came before the error.
        if end < site.data.count { DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { self.client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)) } } else { client?.urlProtocolDidFinishLoading(self) }
    }
    static var session: URLSessionConfiguration { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [FakeServer.self]; return c }
}

private func temporary() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appending(path: "viy-image-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
}
private func code(_ body: () throws -> Void) -> ViyError.Code? { do { try body(); return nil } catch { return (error as? ViyError)?.code } }

@Suite struct SourceTests {
    private let data = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    private func release(_ host: String, _ sum: String? = nil) -> Release {
        Release(version: "13.6", build: "X", size: 200_000, sha256: sum ?? SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), url: URL(string: "https://\(host)/a/mac.ipsw")!)
    }

    @Test func theCatalogIsWhole() throws {
        #expect(Release.all.count >= 2 && Release.all.allSatisfy { $0.sha256?.count == 64 && $0.url.scheme == "https" && $0.url.host() == "updates.cdn-apple.com" && $0.file.contains($0.build) })
        #expect(try Release.find("27").version.hasPrefix("27.") && Release.find("22g120").version == "13.6")
        #expect(code { _ = try Release.find("2") } == .badRequest)
        var newer = Release.all[1]; newer.version = "27.10"
        #expect(try Release.find("27", in: Release.all + [newer]).version == "27.10")
    }

    @Test func aBrokenDownloadGoesOn() throws {
        let home = Home(url: try temporary()); defer { try? FileManager.default.removeItem(at: home.url) }
        let host = "broken.test"; FakeServer.sites.withLock { $0[host] = .init(data: data, breaksAt: [70_000, 150_000]) }
        let file = home.url.appending(path: "got")
        try Download(url: release(host).url, to: file, size: 200_000, session: FakeServer.session, pause: 0) { _ in }.run()
        #expect(try Data(contentsOf: file) == data)
        #expect(FakeServer.sites.withLock { $0[host]!.ranges } == [nil, "bytes=70000-", "bytes=150000-"])
    }

    @Test func aServerWithoutRangesStartsOver() throws {
        let home = Home(url: try temporary()); defer { try? FileManager.default.removeItem(at: home.url) }
        let host = "norange.test"; FakeServer.sites.withLock { $0[host] = .init(data: data, ignoresRange: true) }
        let file = home.url.appending(path: "got"); try data.prefix(1000).write(to: file)
        try Download(url: release(host).url, to: file, size: 200_000, session: FakeServer.session, pause: 0) { _ in }.run()
        #expect(try Data(contentsOf: file) == data)
    }

    @Test func aRefusalAndADeadServerEndIt() throws {
        let home = Home(url: try temporary()); defer { try? FileManager.default.removeItem(at: home.url) }
        FakeServer.sites.withLock { $0["gone.test"] = .init(data: data, status: 404); $0["dead.test"] = .init(data: data, status: 503) }
        for (host, count) in [("gone.test", 1), ("dead.test", 2)] {
            #expect(code { try Download(url: release(host).url, to: home.url.appending(path: host), size: 200_000, session: FakeServer.session, tries: 2, pause: 0) { _ in }.run() } == .internalError)
            #expect(FakeServer.sites.withLock { $0[host]!.ranges.count } == count)
        }
    }

    @Test func onlyAFileWithTheRightSumIsKept() throws {
        let home = Home(url: try temporary()); defer { try? FileManager.default.removeItem(at: home.url) }
        FakeServer.sites.withLock { $0["good.test"] = .init(data: data); $0["bad.test"] = .init(data: data) }
        #expect(code { _ = try release("bad.test", String(repeating: "0", count: 64)).fetch(home, session: FakeServer.session) } == .badRequest)
        #expect(release("bad.test").local(home) == nil)
        let file = try release("good.test").fetch(home, session: FakeServer.session)
        #expect(try Data(contentsOf: file) == data)
        // The second time it is found, without the server.
        #expect(try release("good.test").fetch(home, session: FakeServer.session) == file)
        #expect(FakeServer.sites.withLock { $0["good.test"]!.ranges.count } == 1)
    }

    @Test func aDiskWithoutRoomIsRefusedBefore() throws { #expect(code { try needRoom(.max, at: FileManager.default.temporaryDirectory, what: "x") } == .badRequest) }

    @Test func identityComesFromOtherPrograms() throws {
        let folder = try temporary(); defer { try? FileManager.default.removeItem(at: folder) }
        let who = NewIdentity(ecid: 0x1122334455667788)
        #expect(who.udid == "0000FE00-1122334455667788")
        #expect(code { _ = try NewIdentity(from: folder) } == .badRequest)
        let buddy = folder.appending(path: "Old.vbvm"), tart = folder.appending(path: "tart")
        for f in [buddy, tart] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }
        try who.model.write(to: buddy.appending(path: "HardwareModel")); try who.identifier.write(to: buddy.appending(path: "MachineIdentifier"))
        #expect(try NewIdentity(from: buddy) == who)
        let config = VMConfig(hardwareModel: who.model, machineIdentifier: who.identifier, macAddress: "02:00:00:00:00:01", cpuCount: 4, cpuCountMin: 2, memorySize: 1 << 33, memorySizeMin: 1 << 32)
        try JSONEncoder().encode(config.raw).write(to: tart.appending(path: "config.json"))
        #expect(try NewIdentity(from: tart) == who)

        // And the whole VM into the images.
        let home = Home(url: folder.appending(path: "home"))
        try Data("disk".utf8).write(to: buddy.appending(path: "Disk.img"))
        #expect(code { try home.importImage(buddy, name: "a") } == .badVM)
        try Data("nvram".utf8).write(to: buddy.appending(path: "AuxiliaryStorage"))
        let made = try home.importImage(buddy, name: "a")
        #expect(try Data(contentsOf: made.disk) == Data("disk".utf8) && Data(contentsOf: made.nvram) == Data("nvram".utf8))
        #expect(made.config.machineIdentifier == who.identifier && made.meta.origin == "Old" && home.names(.images) == ["a"])
    }

    /// Whoever made the folder wrote its viy.json too.
    @Test func aVMOfSomebodyElseOpensNoFolders() throws {
        let folder = try temporary(); defer { try? FileManager.default.removeItem(at: folder) }
        let theirs = folder.appending(path: "theirs"), home = Home(url: folder.appending(path: "home"))
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
        for f in ["disk.img", "nvram.bin"] { try Data(f.utf8).write(to: theirs.appending(path: f)) }
        var b = VMBundle(url: theirs, config: VMConfig(hardwareModel: MachineIdentity.v1Model(), machineIdentifier: MachineIdentity.identifier(ecid: 5), macAddress: "02:00:00:00:00:01", cpuCount: 4, cpuCountMin: 2,
                                                       memorySize: 1 << 33, memorySizeMin: 1 << 32), meta: VMMeta())
        b.meta.extras = VMExtras(); b.meta.extras?.shares = [SharedFolder(name: "Users", path: "/Users", writable: true)]; b.meta.macAccount = "github"; b.meta.os = "27.0"
        try b.save()
        let image = try home.importImage(theirs, name: "a"), vm = try home.clone("a", to: "test-1")
        for m in [image.meta, vm.meta] { #expect(m.extras?.shares == nil && m.macAccount == nil && m.os == "27.0") }
        // The original is only read.
        #expect(try VMBundle(url: theirs).meta.extras?.shares?.count == 1)
    }
}

@Suite struct BuilderTests {
    private func options() -> BuildOptions { BuildOptions(release: Release.all[0]) }

    @Test func aBuildIsRememberedAndGivenUp() throws {
        let home = Home(url: try temporary()), store = InMemoryCredentialStore(); defer { try? FileManager.default.removeItem(at: home.url) }
        _ = try Builder(new: "v", options(), home: home, store: store)
        let made = try #require(store.read("macos:v"))
        #expect(made.fields["login"] == Secret("viy") && made.fields["password"]!.reveal().count == 20)
        #expect(home.builds().map(\.name) == ["v"] && home.builds()[0].runs == false && home.builds()[0].record.done.isEmpty)
        let file = try String(contentsOf: home.buildsFolder.appending(path: "v/build.json"), encoding: .utf8)
        #expect(!file.contains(made.fields["password"]!.reveal()))
        #expect(code { _ = try Builder(new: "v", options(), home: home, store: store) } == .vmExists)
        try Builder(existing: "v", home: home, store: store).discard()
        #expect(home.builds().isEmpty && store.read("macos:v") == nil)
        #expect(code { _ = try Builder(existing: "v", home: home, store: store) } == .vmNotFound)
    }

    @Test func anAccountOfThePersonIsUsedAndStays() throws {
        let home = Home(url: try temporary()); defer { try? FileManager.default.removeItem(at: home.url) }
        let mine = Credential(fields: ["login": Secret("me"), "password": Secret("mine")]), store = InMemoryCredentialStore(["macos:v": mine])
        _ = try Builder(new: "v", options(), home: home, store: store)
        try Builder(existing: "v", home: home, store: store).discard()
        #expect(store.read("macos:v") == mine)
    }

    /// A build types the password by itself, so it can't keep to a place or wait for a person.
    @Test func anAccountWithRulesIsNotUsedForABuild() throws {
        let home = Home(url: try temporary()); defer { try? FileManager.default.removeItem(at: home.url) }
        for change in [{ $0.confirm = true }, { $0.binding = try AccountBinding(apps: ["com.apple.Terminal"], sites: []) }] as [(inout Credential) throws -> Void] {
            var c = Credential(fields: ["login": Secret("me"), "password": Secret("mine")]); try change(&c)
            let e = #expect(throws: ViyError.self) { _ = try Builder(new: "v", options(), home: home, store: InMemoryCredentialStore(["macos:v": c])) }
            #expect(e?.code == .badRequest && e?.message.contains("macos:v") == true && home.builds().isEmpty)
        }
        // Also when the rule came after the build had begun.
        let store = InMemoryCredentialStore(); _ = try Builder(new: "v", options(), home: home, store: store)
        var c = try #require(store.read("macos:v")); c.confirm = true; store.write("macos:v", c)
        #expect(throws: ViyError.self) { try Builder(existing: "v", home: home, store: store).checkAccount() }
    }

    @Test func aStageThatFailsIsKeptWithTheWayOn() throws {
        let home = Home(url: try temporary()); defer { try? FileManager.default.removeItem(at: home.url) }
        let file = home.url.appending(path: "no.ipsw"); try Data("not an ipsw".utf8).write(to: file)
        let b = try Builder(new: "v", BuildOptions(file: file), home: home, store: InMemoryCredentialStore())
        #expect { try b.run() } throws: { ($0 as? ViyError)?.hint?.contains("viy image build v --continue") == true }
        let r = home.builds()[0].record
        #expect(r.stage == .ipsw && r.error != nil && r.done.isEmpty && home.names(.images).isEmpty)
    }

    @Test func aLostAccountIsNoticedBeforeTheLongStages() throws {
        let home = Home(url: try temporary()); defer { try? FileManager.default.removeItem(at: home.url) }
        let file = home.url.appending(path: "no.ipsw"); try Data("not an ipsw".utf8).write(to: file)
        _ = try Builder(new: "v", BuildOptions(file: file), home: home, store: InMemoryCredentialStore())
        // Nobody has the user yet: a new account does.
        let empty = InMemoryCredentialStore()
        _ = try? Builder(existing: "v", home: home, store: empty).run()
        #expect(empty.read("macos:v") != nil)
        // The machine has the user with the lost password.
        let folder = home.buildsFolder.appending(path: "v"); var r = try #require(BuildRecord.read(folder))
        r.done = [.ipsw, .install, .firstStart]; try r.write(folder)
        let gone = InMemoryCredentialStore()
        #expect(code { _ = try Builder(existing: "v", home: home, store: gone).run() } == .credentialNotFound)
        #expect(gone.read("macos:v") == nil)
    }

    @Test func badWishesAreRefusedAtOnce() throws {
        let home = Home(url: try temporary()); defer { try? FileManager.default.removeItem(at: home.url) }
        func with(_ change: (inout BuildOptions) -> Void) -> ViyError.Code? { var o = options(); change(&o); return code { _ = try Builder(new: "v", o, home: home, store: InMemoryCredentialStore()) } }
        #expect(with { $0.diskGB = 8 } == .badRequest)
        #expect(with { $0.release!.version = "16.0" } == .badRequest)
        #expect(with { $0.identity = NewIdentity(model: Data([1]), identifier: Data([2])) } == .badVM)
        #expect(home.builds().isEmpty)
        let stages = BuildRecord(options: options(), licenceAccepted: Date()).stages
        #expect(stages == [.ipsw, .install, .firstStart, .tools, .check])
    }

    @Test func aMachineIsReservedAndGoesToItsFolder() throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let far = root.appending(path: "far"), home = Home(url: root.appending(path: "home"), folders: [far]), store = InMemoryCredentialStore()
        for f in [far, home.url] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true) }
        func with(_ name: String = "v", _ change: (inout BuildOptions) -> Void = { _ in }) -> ViyError.Code? { var o = options(); o.machine = NewMachine(folder: far); change(&o); return code { _ = try Builder(new: name, o, home: home, store: store) } }
        #expect(with { $0.model = .v2 } == .badRequest, "13.6 runs only on v1")
        #expect(with { $0.machine!.folder = root } == .badRequest && with { $0.machine!.display = ScreenSize(100, 100) } == .badRequest)
        #expect(home.builds().isEmpty && with { $0.model = .v1; $0.release!.version = "15.1" } == nil, "a person can set up any of them")
        let r = home.builds()[0].record
        #expect(r.stages == [.ipsw, .install] && r.options.identity?.udid?.hasPrefix("0000FE00-") == true && !r.madeAccount && store.read("macos:v") == nil)
        #expect(code { _ = try home.target(.vms, "V") } == .vmExists && with("V") == .vmExists)
        // As after an installation.
        let work = far.appending(path: ".build-v"), machine = VMBundle(url: work.appending(path: "machine"), config: VMConfig(hardwareModel: r.options.identity!.model, machineIdentifier: r.options.identity!.identifier, macAddress: "5a:94:ef:01:02:03", cpuCount: 4, cpuCountMin: 2, memorySize: 8 << 30, memorySizeMin: 4 << 30), meta: VMMeta())
        try FileManager.default.createDirectory(at: machine.url, withIntermediateDirectories: true); try machine.save()
        var done = r; done.done = [.ipsw, .install]; done.options.machine!.display = ScreenSize(1440, 900); try done.write(home.buildsFolder.appending(path: "v"))
        let made = try Builder(existing: "v", home: home, store: store).run()
        #expect(made.url.path == far.appending(path: "v").path && made.config.display == (1440, 900) && made.meta.needsSetup == true && made.meta.macAccount == nil)
        #expect(home.names(.vms) == ["v"] && home.names(.images).isEmpty && home.builds().isEmpty && !FileManager.default.fileExists(atPath: work.path))
        #expect(home.list().first?.needsSetup == true)
    }

    @Test func aMachineWhoseDiskIsGoneWaitsForIt() throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let far = root.appending(path: "far"), home = Home(url: root.appending(path: "home"), folders: [far])
        try FileManager.default.createDirectory(at: far, withIntermediateDirectories: true)
        var o = options(); o.machine = NewMachine(folder: far)
        _ = try Builder(new: "v", o, home: home, store: InMemoryCredentialStore())
        try FileManager.default.removeItem(at: far)
        let b = try Builder(existing: "v", home: home, store: InMemoryCredentialStore())
        #expect(code { _ = try b.run() } == .badRequest && code { try b.discard() } == .badRequest && home.builds().count == 1)
    }

    @Test func automaticSetupTriesTheTextFirst() throws {
        let home = Home(url: try temporary()); defer { try? FileManager.default.removeItem(at: home.url) }
        let b = try Builder(new: "v", options(), home: home, store: InMemoryCredentialStore(), checkText: { throw ViyError(.internalError, "no text") })
        #expect { try b.run() } throws: { ($0 as? ViyError)?.message == "no text" }
        #expect(home.builds()[0].record.done.isEmpty && !FileManager.default.fileExists(atPath: home.url.appending(path: "ipsw").path), "nothing was downloaded")
    }

    @Test func aFailedInstallationSaysWhy() {
        func wrap(_ e: NSError) -> NSError { NSError(domain: VZErrorDomain, code: VZError.Code.installationFailed.rawValue, userInfo: [NSUnderlyingErrorKey: e, NSLocalizedDescriptionKey: "Installation failed."]) }
        #expect(Installer.explain(wrap(wrap(NSError(domain: VZErrorDomain, code: VZError.Code.virtualMachineLimitExceeded.rawValue)))).code == .vmLimit)
        let unsigned = Installer.explain(wrap(NSError(domain: "com.apple.MobileDevice.MobileRestore", code: 11, userInfo: [NSLocalizedDescriptionKey: "Failed to copy auth install options in DFU mode."])))
        #expect(unsigned.hint?.contains("network") == true && Installer.isWorthAnotherTry(unsigned) && !Installer.isWorthAnotherTry(Installer.noPlace))
        let e = Installer.explain(wrap(NSError(domain: "AMRestore", code: 11, userInfo: [NSLocalizedDescriptionKey: "No device."])))
        #expect(e.code == .vmFailed && e.message.contains("Installation failed.") && e.message.contains("No device. (AMRestore 11)"))
    }

    @Test func onlyAStepInTheGuestIsDoneTwice() {
        let late = ViyError(.timeout, "This screen is not known.")
        for s in [BuildStage.firstStart, .tools, .accessibility, .check] { #expect(Builder.isWorthRepeating(late, s, goesOn: false)) }
        for s in [BuildStage.ipsw, .install] { #expect(!Builder.isWorthRepeating(late, s, goesOn: false)) }
        #expect(!Builder.isWorthRepeating(late, .firstStart, goesOn: true), "a person may have helped that VM along")
        #expect(!Builder.isWorthRepeating(ViyError(.vmLimit, "x"), .firstStart, goesOn: false))
    }

    @Test func twoInstallationsWithOneECIDAreKeptApart() throws {
        let home = Home(url: try temporary()), id = NewIdentity(ecid: 0x1122334455667788); defer { try? FileManager.default.removeItem(at: home.url) }
        func going(_ name: String, _ stage: BuildStage, _ identity: NewIdentity?) throws -> VMLock {
            var o = options(); o.identity = identity
            var r = BuildRecord(options: o, licenceAccepted: Date()); r.stage = stage
            let f = home.buildsFolder.appending(path: name)
            try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true); try r.write(f)
            return try VMLock(f, .exclusive)
        }
        let a = try going("a", .install, id), b = try going("b", .firstStart, id), c = try going("c", .install, nil)
        #expect(home.installing(id, except: "x") == "a" && home.installing(id, except: "a") == nil)
        #expect(home.installing(NewIdentity(ecid: 1), except: "x") == nil && home.installing(nil, except: "x") == nil)
        #expect(home.placesTaken(except: "x") == 2 && home.placesTaken(except: "a") == 1)
        a.release()
        // A process that another test starts just now has the lock too until it has begun.
        for _ in 0..<50 where home.installing(id, except: "x") != nil { usleep(10_000) }
        #expect(home.installing(id, except: "x") == nil && home.placesTaken(except: "x") == 1)
        b.release(); c.release()
    }
}
