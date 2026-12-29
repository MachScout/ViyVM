import Foundation
import Synchronization
import Testing
@testable import ViyCore
import ViyProtocol

/// A registry in memory. Each test has one with a host of its own.
private final class FakeRegistry: URLProtocol, @unchecked Sendable {
    struct Site {
        var blobs: [String: Data] = [:], manifests: [String: Data] = [:], log: [String] = []
        /// Asks for this header, in the way that `challenge` says.
        var wanted: String?, challenge = "Basic realm=\"x\""
        /// So many of the next requests fail, and from this upload on all of them.
        var failures = 0, uploadsLeft = Int.max
        /// Sends everybody on to this host.
        var onward: String?
        func count(_ word: String) -> Int { log.count { $0.contains(word) } }
    }
    static let sites = Mutex<[String: Site]>([:])
    static func site(_ host: String) -> Site { sites.withLock { $0[host]! } }
    static func change(_ host: String, _ body: (inout Site) -> Void) { sites.withLock { body(&$0[host, default: Site()]) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, sent = body
        if let to = Self.site(url.host()!).onward {
            var there = URLComponents(url: url, resolvingAgainstBaseURL: false)!; there.host = to
            var next = request; next.url = there.url
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: HTTPURLResponse(url: url, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": there.string!])!)
            return
        }
        let (status, headers, data) = Self.sites.withLock { all in Self.answer(&all[url.host()!]!, request.httpMethod!, url, request, sent) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        if request.httpMethod != "HEAD" { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }

    private var body: Data {
        if let d = request.httpBody { return d }
        guard let s = request.httpBodyStream else { return Data() }
        s.open(); defer { s.close() }
        var out = Data(), part = [UInt8](repeating: 0, count: 1 << 16)
        while true { let n = s.read(&part, maxLength: part.count); if n <= 0 { return out }; out.append(contentsOf: part[..<n]) }
    }

    private static func answer(_ s: inout Site, _ method: String, _ url: URL, _ request: URLRequest, _ body: Data) -> (Int, [String: String], Data) {
        let query = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { a, _ in a }, header = request.value(forHTTPHeaderField: "Authorization")
        s.log.append("\(method) \(url.path)" + (query["mount"].map { " mount \($0)" } ?? ""))
        if s.failures > 0 { s.failures -= 1; return (503, [:], Data()) }
        if url.path == "/token" { return header == "Basic bWU6cHc=" && query["scope"] != nil ? (200, [:], Data(#"{"token":"T"}"#.utf8)) : (401, [:], Data()) }
        if let wanted = s.wanted, header != wanted { return (401, ["WWW-Authenticate": s.challenge], Data()) }
        let parts = url.path.split(separator: "/").map(String.init)
        if parts == ["v2"] { return (200, [:], Data()) }
        let last = parts.last!, repository = parts.dropFirst().prefix { $0 != "blobs" && $0 != "manifests" }.joined(separator: "/")
        if parts.contains("manifests") {
            if method == "PUT" { s.manifests["\(repository) \(last)"] = body; s.manifests["\(repository) \(Digested(body).digest)"] = body; return (201, [:], Data()) }
            return s.manifests["\(repository) \(last)"].map { (200, [:], $0) } ?? (404, [:], Data())
        }
        switch method {
        case "POST":
            if let m = query["mount"], let from = query["from"], let have = s.blobs["\(from) \(m)"] { s.blobs["\(repository) \(m)"] = have; return (201, [:], Data()) }
            guard s.uploadsLeft > 0 else { return (400, [:], Data(#"{"errors":[{"code":"DENIED","message":"no more"}]}"#.utf8)) }
            s.uploadsLeft -= 1
            return (202, ["Location": "/v2/\(repository)/blobs/uploads/1?state=a%2Fb"], Data())
        case "PUT":
            guard let d = query["digest"], query["state"] == "a/b", Digested(body).digest == d else { return (400, [:], Data()) }
            s.blobs["\(repository) \(d)"] = body; return (201, [:], Data())
        default: return s.blobs["\(repository) \(last)"].map { (200, [:], $0) } ?? (404, [:], Data())
        }
    }

    static func client(_ host: String, login: Credential? = nil) throws -> RegistryClient {
        change(host) { _ in }
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [FakeRegistry.self]
        return try RegistryClient(host, login: login, session: c, pause: 0)
    }
}

private let MB = 1 << 20
private let me = Credential(fields: ["login": Secret("me"), "password": Secret("pw")])

extension TestHome {
    /// An image with a disk of 1 MB pieces, each filled with one number; 0 is a hole.
    @discardableResult
    fileprivate func image(_ name: String, _ pieces: [UInt8], tail: Int = 0) throws -> VMBundle {
        let b = try add(.images, name)
        try? FileManager.default.removeItem(at: b.disk)
        let d = try DiskFile(b.disk, write: true)
        try d.resize(Int64(pieces.count * MB + tail))
        for (i, n) in pieces.enumerated() where n != 0 { try d.write(Data(repeating: n, count: MB), Int64(i * MB)) }
        if tail > 0 { try d.write(Data(repeating: 9, count: tail), Int64(pieces.count * MB)) }
        return b
    }
    fileprivate func disk(_ name: String) throws -> Data { try Data(contentsOf: home.open(.images, name).disk) }
    fileprivate var leftovers: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: home.folder(.images).path)) ?? []).filter { $0.hasPrefix(".") } }
}

@Suite struct ImageReferenceTests {
    @Test func namesAreRead() throws {
        let a = try ImageReference("registry.lan:5000/macos/sequoia-xcode:16.4"), sum = "sha256:" + String(repeating: "a", count: 64)
        #expect(a.host == "registry.lan:5000" && a.repository == "macos/sequoia-xcode" && a.tag == "16.4" && a.digest == nil && a.localName == "sequoia-xcode-16.4")
        #expect("\(a)" == "registry.lan:5000/macos/sequoia-xcode:16.4")
        let b = try ImageReference("localhost/x@\(sum)")
        #expect(b.version == sum && b.localName == "x-aaaaaaaaaaaa")
        #expect(try ImageReference("r.lan/x:1@\(sum)").version == sum)
    }

    @Test(arguments: ["", "sequoia", "macos/sequoia:1", "r.lan/x", "r.lan/:1", "r.lan/X:1", "r.lan/../x:1", "r.lan/x:a/b", "r.lan/x@sha256:12", "https://r.lan/x:1", "me:pw@r.lan/x:1", "r.lan/x:1?a=b"])
    func badNamesAreExplained(text: String) { #expect(code { _ = try ImageReference(text) } == .badRequest) }
}

@Suite struct ImageManifestTests {
    private func manifest(_ change: (inout ImageManifest) -> Void) throws -> Data {
        func blob(_ type: String, _ d: Data) -> ImageManifest.Blob { let s = Digested(d); return .init(mediaType: type, size: s.size, digest: s.digest) }
        var m = ImageManifest(config: blob(ImageManifest.settingsType, ImageManifest.settings),
                              layers: [blob(ImageManifest.configType, Data("{}".utf8)), ImageManifest.piece(Digested(Data([1])), of: Digested(Data([1, 2]))), blob(ImageManifest.nvramType, Data([3]))], annotations: [ImageManifest.diskSize: "2"])
        change(&m)
        return try m.encoded()
    }

    @Test func theLayoutIsThatOfTart() throws {
        let m = try ImageManifest(manifest { _ in })
        #expect(m.layers.map(\.mediaType) == ["application/vnd.cirruslabs.tart.config.v1", "application/vnd.cirruslabs.tart.disk.v2", "application/vnd.cirruslabs.tart.nvram.v1"])
        #expect(try m.pieces() == [.init(blob: m.layers[1], at: 0, size: 2, digest: Digested(Data([1, 2])).digest)])
    }

    @Test func damagedOnesAreRefused() throws {
        let bad: [(inout ImageManifest) -> Void] = [
            { $0.layers.removeFirst() }, { $0.layers.removeLast() }, { $0.layers.swapAt(0, 1) }, { $0.schemaVersion = 1 },
            { $0.layers[1].digest = "sha256:../../x" }, { $0.layers[1].size = -1 }, { $0.layers[1].annotations = nil },
            { $0.layers[1].annotations![ImageManifest.pieceSize] = "-2" }, { $0.layers[1].annotations![ImageManifest.pieceSize] = "9999999999999" },
            { $0.layers[1].annotations![ImageManifest.pieceDigest] = "x" }, { $0.annotations![ImageManifest.diskSize] = "3" },
            { $0.layers[1].mediaType = "application/vnd.cirruslabs.tart.disk.asif.overlay.v1" }]
        for (i, change) in bad.enumerated() { #expect(code { _ = try ImageManifest(manifest(change)) } == .badVM, "\(i)") }
        #expect(code { _ = try ImageManifest(Data("[]".utf8)) } == .badVM)
        #expect(code { _ = try ImageManifest(Data(#"{"schemaVersion":2,"manifests":[]}"#.utf8)) } == .badVM)
    }
}

@Suite struct DiskPieceTests {
    @Test func packingGivesTheSameBack() throws {
        let d = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* $0 >> 7) }), packed = try LZ4.pack(d)
        #expect(try LZ4.unpack(packed, size: d.count) == d)
        #expect(try LZ4.pack(Data(count: MB)).count < 20_000)
        #expect(code { _ = try LZ4.unpack(packed, size: d.count + 1) } == .badVM)
        #expect(code { _ = try LZ4.unpack(Data("nonsense".utf8), size: 10) } == .badVM)
        #expect(code { _ = try LZ4.unpack(Data(), size: 10) } == .badVM)
    }

    @Test func onlyWhatIsDifferentIsWritten() throws {
        let t = TestHome(), d = try DiskFile(t.home.url.appending(path: "d"), write: true)
        // APFS fills holes under 16 MB between data when it flushes a file, seen on macOS 27.4. So the ones here are not smaller.
        let gap = 16 * MB, all = 2 * gap + MB
        try d.resize(Int64(all))
        #expect(d.isHole(0, all))
        try d.write(Data(count: MB), 0)
        #expect(d.isHole(0, all))
        try d.write(Data(repeating: 7, count: MB), Int64(gap))
        #expect(d.isHole(0, gap) && !d.isHole(Int64(gap), MB))
        #expect(try d.digest(Int64(gap), MB) == Digested(Data(repeating: 7, count: MB)).digest)
        // Zeros over something give the place back.
        try d.write(Data(count: MB), Int64(gap))
        #expect(d.isHole(0, all))
    }

    @Test func theFirstFailureEndsAll() {
        struct Stop: Error {}
        let done = Mutex(0)
        #expect(throws: Stop.self) { try parallel(10_000, width: 4) { i in if i == 5 { throw Stop() }; usleep(100); done.withLock { $0 += 1 } } }
        #expect(done.withLock { $0 } < 9_000)
    }

    /// A push took 10 GB of memory: what Foundation hands out stayed until the thread ended, and a thread sends many pieces.
    @Test func aPieceLeavesNothingInMemory() throws {
        final class Held: NSObject, @unchecked Sendable {
            static let alive = Mutex(0)
            override init() { super.init(); Self.alive.withLock { $0 += 1 } }
            deinit { Self.alive.withLock { $0 -= 1 } }
        }
        let most = Mutex(0)
        try parallel(50, width: 1) { _ in
            _ = Unmanaged.passRetained(Held()).autorelease()
            let now = Held.alive.withLock { $0 }
            most.withLock { $0 = max($0, now) }
        }
        #expect(most.withLock { $0 } == 1)
    }
}

@Suite(.serialized) struct ImageTransferTests {
    let a = TestHome(), b = TestHome()
    let host = "r\(UInt32.random(in: 0...UInt32.max)).lan"
    private var site: FakeRegistry.Site { FakeRegistry.site(host) }
    private func ref(_ rest: String) throws -> ImageReference { try ImageReference("\(host)/\(rest)") }

    @Test func anImageComesOutAsItWentIn() throws {
        let client = try FakeRegistry.client(host); defer { client.close() }
        // The second hole is as big as APFS leaves it, see onlyWhatIsDifferentIsWritten.
        var image = try a.image("one", [1, 0, 2] + Array(repeating: 0, count: 16) + [1], tail: 5000)
        image.meta.macAccount = "macos:one"; image.meta.os = "15.6.1"; try image.save()
        try Data("memory".utf8).write(to: image.savedState)
        let sent = try a.home.push("one", to: ref("macos/one:1"), client, pieceMB: 1)
        #expect(sent.pieces == 21 && sent.reference == "\(host)/macos/one:1")
        #expect(try a.home.open(.images, "one").meta.registry == RegistryMark(reference: sent.reference, digest: sent.digest))

        let got = try b.home.pull(ref("macos/one:1"), client), copy = try b.home.open(.images, "one-1")
        #expect(got.name == "one-1" && got.digest == sent.digest && got.moved == 4)
        #expect(try b.disk("one-1") == a.disk("one"))
        #expect(try Data(contentsOf: copy.nvram) == Data("nvram".utf8))
        #expect(copy.config == image.config && copy.meta.macAccount == "macos:one" && copy.meta.os == "15.6.1" && copy.savedAt == nil)
        #expect(try DiskFile(copy.disk).isHole(Int64(3 * MB), 16 * MB))
        #expect(b.leftovers.isEmpty)
        // The second time it is only looked at.
        let before = site.count("blobs")
        #expect(try b.home.pull(ref("macos/one:1"), client).moved == 0)
        #expect(site.count("blobs") == before)
        // What is made of it is something else now.
        #expect(try b.home.clone("one-1", to: "vm").meta.registry == nil)
        #expect(b.home.list().first { $0.kind == "image" }?.registry?.digest == sent.digest)
    }

    @Test func theNextVersionCostsTheDifference() throws {
        let client = try FakeRegistry.client(host); defer { client.close() }
        try a.image("one", [1, 2, 3, 0, 5]); try a.image("two", [1, 2, 4, 6, 0])
        _ = try a.home.push("one", to: ref("macos/one:1"), client, pieceMB: 1)
        // Into another repository: what the first has is taken over inside of the registry.
        let sent = try a.home.push("two", to: ref("macos/two:1"), client, pieceMB: 1)
        #expect(sent.moved == 2 && site.count("mount") == 2)
        _ = try b.home.pull(ref("macos/one:1"), client)
        let got = try b.home.pull(ref("macos/two:1"), client)
        #expect(got.moved == 2)
        #expect(try b.disk("two-1") == a.disk("two") && b.disk("one-1") == a.disk("one"))
        #expect(try DiskFile(b.home.open(.images, "two-1").disk).isHole(Int64(4 * MB), MB))
    }

    @Test func aPushThatBrokeOffGoesOn() throws {
        let client = try FakeRegistry.client(host); defer { client.close() }
        try a.image("one", [1, 2, 3, 4, 5, 6, 7, 8])
        FakeRegistry.change(host) { $0.uploadsLeft = 6 }
        #expect(code { _ = try a.home.push("one", to: ref("one:1"), client, pieceMB: 1) } == .registryFailed)
        #expect(site.manifests.isEmpty)
        #expect(try a.home.open(.images, "one").meta.registry == nil)
        let have = site.blobs.count
        FakeRegistry.change(host) { $0.uploadsLeft = .max }
        #expect(have > 3)
        #expect(try a.home.push("one", to: ref("one:1"), client, pieceMB: 1).moved == 11 - have)
    }

    @Test func aPullThatBrokeOffGoesOn() throws {
        let client = try FakeRegistry.client(host); defer { client.close() }
        try a.image("one", [1, 2, 3, 4, 5, 6, 7, 8])
        _ = try a.home.push("one", to: ref("one:1"), client, pieceMB: 1)
        let key = "one " + Digested(try LZ4.pack(Data(repeating: 8, count: MB))).digest, last = site.blobs[key]!
        // Damaged in the registry.
        FakeRegistry.change(host) { $0.blobs[key]![9] ^= 1 }
        #expect(code { _ = try b.home.pull(ref("one:1"), client) } == .registryFailed)
        #expect(b.home.names(.images).isEmpty && b.leftovers.count == 1)
        FakeRegistry.change(host) { $0.blobs[key] = last }
        // How many were there depends on the threads, but the first ones were.
        #expect(try b.home.pull(ref("one:1"), client).moved < 8)
        #expect(try b.disk("one-1") == a.disk("one") && b.leftovers.isEmpty)
    }

    @Test func anImageIsOnlyReplacedWhenAsked() throws {
        let client = try FakeRegistry.client(host); defer { client.close() }
        try a.image("one", [1, 2]); _ = try a.home.push("one", to: ref("x:1"), client, pieceMB: 1); _ = try b.home.pull(ref("x:1"), client)
        try a.image("two", [1, 3]); let new = try a.home.push("two", to: ref("x:1"), client, pieceMB: 1)
        #expect(code { _ = try b.home.pull(ref("x:1"), client) } == .vmExists)
        #expect(try b.disk("x-1") == a.disk("one"))
        #expect(try b.home.pull(ref("x:1"), as: "other", client).name == "other")
        #expect(try b.home.pull(ref("x:1"), client, replace: true).digest == new.digest)
        #expect(try b.disk("x-1") == a.disk("two") && b.leftovers.isEmpty)
    }

    /// An agent could else do more in the VMs of the next version of an image.
    @Test func aNewerImageKeepsTheRules() throws {
        let client = try FakeRegistry.client(host); defer { client.close() }
        try a.image("one", [1, 2]); _ = try a.home.push("one", to: ref("x:1"), client, pieceMB: 1)
        try a.home.changePolicy("one") { $0[.root] = .deny }
        try a.image("two", [1, 3]); try a.home.changePolicy("two") { $0[.files] = .deny }
        _ = try b.home.pull(ref("x:1"), client)
        try b.home.changePolicy("x-1") { $0[.input] = .deny }
        let mine = try b.home.policy("x-1").rulesAlone
        _ = try a.home.push("two", to: ref("x:1"), client, pieceMB: 1); _ = try b.home.pull(ref("x:1"), client, replace: true)
        #expect(try b.disk("x-1") == a.disk("two") && b.home.policy("x-1").rulesAlone == mine)
        #expect(try b.home.clone("x-1", to: "vm").url.path == b.home.open(.vms, "vm").url.path && b.home.policy("vm")[.input] == .deny)
        // The rules of the Mac that pushed it stay there, and another name has none.
        #expect(try b.home.pull(ref("x:1"), as: "other", client).name == "other" && b.home.policy("other").isEmpty)
        // Rules that can't be read let nothing but looking through, and go on doing so.
        let file = try b.home.open(.images, "x-1").url.appending(path: Home.policyName)
        try Data("{".utf8).write(to: file)
        _ = try a.home.push("one", to: ref("x:1"), client, pieceMB: 1); _ = try b.home.pull(ref("x:1"), client, replace: true)
        #expect(try b.disk("x-1") == a.disk("one") && Data(contentsOf: file) == Data("{".utf8))
        #expect(code { _ = try b.home.policy("x-1") } == .notAllowed)
    }

    /// Its state works only on the Mac that saved it, and without the state it is only a disk that was in use.
    @Test func aReadyImageIsNotPushed() throws {
        let client = try FakeRegistry.client(host); defer { client.close() }
        var image = try a.image("one-ready", [1])
        image.meta.ready = ReadyMark(image: "one", use: "", key: "k"); try image.save()
        #expect { _ = try a.home.push("one-ready", to: ref("x:1"), client, pieceMB: 1) } throws: { e in (e as? ViyError)?.hint?.contains("made from, one,") == true }
        #expect(site.log.isEmpty)
    }

    /// Both would be made anew for nothing, which takes minutes and a place for a VM.
    @Test func aPushPutsNothingOutOfDate() throws {
        let client = try FakeRegistry.client(host); defer { client.close() }
        try a.image("one", [1, 2])
        func marks() throws -> [String] { let b = try a.home.open(.images, "one"); return try [ReadyMark.key(of: b, network: false)] + TestImage(b).stamp }
        let before = try marks()
        _ = try a.home.push("one", to: ref("x:1"), client, pieceMB: 1)
        #expect(try marks() == before && a.home.open(.images, "one").meta.registry != nil)
    }

    @Test func aStrangeImageCanNotReachThisMac() throws {
        let client = try FakeRegistry.client(host); defer { client.close() }
        var image = try a.image("one", [1])
        image.meta.extras = { var e = VMExtras(); e.shares = [SharedFolder(name: "all", path: "/", writable: true)]; return e }()
        image.meta.macAccount = "bank"; try image.save()
        image.meta.ready = ReadyMark(image: "one", use: "", key: "k", tests: true)
        _ = try a.home.push("one", to: ref("x:1"), client, pieceMB: 1)
        // Neither what we push nor what somebody else wrote into the description.
        let key = "x 1", m = try ImageManifest(site.manifests[key]!)
        #expect(m.annotations![ImageManifest.meta]?.contains("bank") == false && m.annotations![ImageManifest.meta]?.contains("shares") == false)
        var evil = m; evil.annotations![ImageManifest.meta] = String(decoding: try VMBundle.encoder.encode(image.meta), as: UTF8.self)
        let data = try evil.encoded(); FakeRegistry.change(host) { $0.manifests[key] = data }
        _ = try b.home.pull(ref("x:1"), client)
        let meta = try b.home.open(.images, "x-1").meta
        #expect(meta.extras == nil && meta.macAccount == nil && meta.ready == nil)
    }

    @Test func aDigestMeansExactlyThatImage() throws {
        let client = try FakeRegistry.client(host); defer { client.close() }
        try a.image("one", [1]); let r = try a.home.push("one", to: ref("x:1"), client, pieceMB: 1)
        #expect(try b.home.pull(ref("x@\(r.digest)"), client).name == "x-" + r.digest.dropFirst(7).prefix(12))
        FakeRegistry.change(host) { s in s.manifests["x \(r.digest)"]!.append(32) }
        #expect(code { _ = try b.home.pull(ref("x@\(r.digest)"), as: "y", client) } == .registryFailed)
        #expect(code { _ = try a.home.push("one", to: ref("x@\(r.digest)"), client) } == .badRequest)
    }

    @Test func loginsAreSentWhenAskedFor() throws {
        let client = try FakeRegistry.client(host, login: me), nobody = try FakeRegistry.client(host); defer { client.close(); nobody.close() }
        FakeRegistry.change(host) { $0.wanted = "Basic bWU6cHc=" }
        try client.check()
        #expect(code { try nobody.check() } == .registryFailed)
        // With a server that gives out tokens.
        let other = try FakeRegistry.client(host, login: me), wrong = try FakeRegistry.client(host, login: Credential(fields: ["login": Secret("me"), "password": Secret("no")])); defer { other.close(); wrong.close() }
        FakeRegistry.change(host) { [host] in $0.wanted = "Bearer T"; $0.challenge = "Bearer realm=\"https://\(host)/token\",service=\"r\"" }
        #expect(try !other.has("sha256:" + String(repeating: "0", count: 64), in: "x"))
        #expect(code { _ = try wrong.has("sha256:" + String(repeating: "0", count: 64), in: "x") } == .registryFailed)
        // Never without encryption.
        let third = try FakeRegistry.client(host, login: me); defer { third.close() }
        FakeRegistry.change(host) { [host] in $0.challenge = "Bearer realm=\"http://\(host)/token\"" }
        #expect(code { _ = try third.has("sha256:" + String(repeating: "0", count: 64), in: "x") } == .registryFailed)
    }

    /// The one it leads to would say where to log in, and get the login.
    @Test func aRedirectGetsNoLogin() throws {
        let other = "else-" + host, client = try FakeRegistry.client(host, login: me); defer { client.close() }
        FakeRegistry.change(host) { $0.onward = other }
        FakeRegistry.change(other) { $0.wanted = "Bearer T"; $0.challenge = "Bearer realm=\"https://\(other)/token\",service=\"x\"" }
        #expect(code { try client.check() } == .registryFailed)
        #expect(FakeRegistry.site(other).count("/token") == 0)
    }

    @Test func aShortFaultIsWaitedOut() throws {
        let client = try FakeRegistry.client(host); defer { client.close() }
        FakeRegistry.change(host) { $0.failures = 4 }
        try client.check()
        FakeRegistry.change(host) { $0.failures = 5 }
        #expect(code { try client.check() } == .registryFailed)
        #expect(code { _ = try client.manifest(ref("none:1")) } == .registryFailed)
    }

    @Test func scriptsGiveTheLoginInTheEnvironment() throws {
        let all = ["VIY_REGISTRY": "r.lan", "VIY_REGISTRY_USER": "me", "VIY_REGISTRY_PASSWORD": "pw"], store = InMemoryCredentialStore(["r.lan": Credential(fields: ["login": Secret("saved")])])
        #expect(try RegistryLogins.find("r.lan", environment: all) { store } == me)
        // It is not shown to another registry.
        #expect(try RegistryLogins.find("other.lan", environment: all) { store } == nil)
        #expect(try RegistryLogins.find("r.lan", environment: [:]) { store }?.fields["login"] == Secret("saved"))
    }

    @Test func aMissingPasswordOfAPulledImageIsTold() throws {
        var i = try a.image("x-1", [1]); i.meta.macAccount = "macos:x"; try i.save()
        #expect(AccountNote.text(image: "x-1", a.home, InMemoryCredentialStore())?.contains("viy credentials set macos:x ") == true)
        #expect(AccountNote.text(image: "x-1", a.home, InMemoryCredentialStore(["macos:x": me])) == nil)
    }
}

/// Against a registry that runs, for example zot on this Mac:
/// VIY_TEST_REGISTRY=127.0.0.1:5000 VIY_TEST_REGISTRY_USER=ci VIY_TEST_REGISTRY_PASSWORD=… scripts/test.sh --filter RealRegistry
@Suite(.enabled(if: ProcessInfo.processInfo.environment["VIY_TEST_REGISTRY"] != nil)) struct RealRegistryTests {
    let a = TestHome(), b = TestHome()

    @Test func imagesGoThereAndBack() throws {
        let e = ProcessInfo.processInfo.environment, host = e["VIY_TEST_REGISTRY"]!, name = "viy-test-\(UInt32.random(in: 0...UInt32.max))"
        let login = e["VIY_TEST_REGISTRY_USER"].map { Credential(fields: ["login": Secret($0), "password": Secret(e["VIY_TEST_REGISTRY_PASSWORD"] ?? "")]) }
        let client = try RegistryClient(host, insecure: true, login: login); defer { client.close() }
        try client.check()
        try a.image("one", [1, 2, 3, 0, 0, 5], tail: 5000); try a.image("two", [1, 2, 4, 6, 0, 5], tail: 5000)
        let one = try ImageReference("\(host)/\(name)/one:1"), two = try ImageReference("\(host)/\(name)/two:1")
        let sent = try a.home.push("one", to: one, client, pieceMB: 1)
        #expect(sent.moved == 5)
        #expect(try a.home.push("one", to: one, client, pieceMB: 1).moved == 0)
        #expect(try a.home.push("two", to: two, client, pieceMB: 1).moved == 2)
        #expect(try b.home.pull(one, client).digest == sent.digest)
        #expect(try b.home.pull(two, client).moved == 2)
        #expect(try b.disk("one-1") == a.disk("one") && b.disk("two-1") == a.disk("two"))
        #expect(try b.home.pull(ImageReference("\(host)/\(name)/one@\(sent.digest)"), client).digest == sent.digest)
        #expect(code { _ = try b.home.pull(ImageReference("\(host)/\(name)/one:2"), client) } == .registryFailed)
        if login != nil {
            let nobody = try RegistryClient(host, insecure: true), wrong = try RegistryClient(host, insecure: true, login: Credential(fields: ["login": Secret("ci"), "password": Secret("wrong")])); defer { nobody.close(); wrong.close() }
            #expect(code { _ = try b.home.pull(one, as: "x", nobody) } == .registryFailed)
            #expect(code { try wrong.check() } == .registryFailed)
        }
    }
}
