import Foundation
import ViyProtocol

/// Where tests run: this Mac, or another one of `viy macs`. Each has one run at a time, because tests on one Mac take turns anyway.
public struct TestMac: Sendable {
    /// What `--macs` calls this Mac.
    public static let here = "here"
    /// As `--macs` names it. Nil for this Mac when nobody asked for Macs.
    public var mac: String?
    public var images: [TestImage]
    /// Another Mac, for ssh.
    var link: Mac?
    /// Why it can't be used.
    public var error: ViyError?
    public init(mac: String? = nil, images: [TestImage], link: Mac? = nil, error: ViyError? = nil) { self.mac = mac; self.images = images; self.link = link; self.error = error }

    var name: String { Self.name(mac) }
    /// Where, in a sentence.
    static func name(_ mac: String?) -> String { mac == nil || mac == here ? "on this Mac" : "on \(mac!)" }

    /// The Macs of `--macs` with their images, asked all at the same time. One that can't be used says why and has none.
    public static func find(_ names: [String]?, _ home: Home, support: URL = Home.defaultURL) throws -> [TestMac] {
        var wanted: [String] = []
        for n in names ?? [] where !wanted.contains(n) { wanted.append(n) }
        if wanted.isEmpty || wanted == [here] { return [TestMac(images: home.testImages())] }
        return try parallel(wanted.map { try ($0, $0 == here ? nil : Mac.named($0, support: support)) }) { name, link in
            guard let link else { return TestMac(mac: name, images: home.testImages()) }
            do {
                try check(link)
                return TestMac(mac: name, images: (try FarDesk(link).ask(.images).decode() as [TestImage]).filter(\.isForTests), link: link)
            } catch { return TestMac(mac: name, images: [], link: link, error: error as? ViyError ?? ViyError(.macUnavailable, "\(error)")) }
        }
    }

    /// Whether a VM can start there now. Another version of ViyVM is an error of the link.
    static func check(_ mac: Mac) throws {
        let about = try SSHLink(mac).about()
        guard about.loggedIn else { throw ViyError(.macUnavailable, "Nobody is logged in at the screen of \(mac.name), so no VM starts there.") }
        if let e = about.trouble { throw e }
    }

    /// Deletes VMs whose tests are gone. After tests that were ended their VM still has an owner for a moment, on another Mac: the end of the
    /// connection has to get there. The lock of the tests is free as soon as it did.
    public static func sweep(_ mac: Mac?, _ home: Home, afterAnEnd: Bool = true, _ say: (String) -> Void) {
        guard let mac else { return home.sweepTestVMs(say) }
        do {
            let desk = try FarDesk(mac), end = Date().addingTimeInterval(15)
            // Others may have taken it at once; they delete such VMs themselves.
            while afterAnEnd, try desk.ask(.lock) != .bool(true), Date() < end { usleep(200_000) }
            for line in try desk.ask(.sweep).decode() as [String] { say(line) }
        } catch { say("could not look for VMs of ended tests on \(mac.name), the next tests there do it: \((error as? ViyError)?.message ?? "\(error)")") }
    }

    /// Gives every wish to a Mac that is free and has an image for it, first those that the fewest have. `check` asks a Mac once more before
    /// each run; when it says no, its wish goes to another one and it gets no more. Returns when all are done, or `go` says no more, with the
    /// places of the wishes that nobody took.
    @discardableResult
    static func handOut(_ wishes: [TestWish], to places: [TestMac], while go: @escaping @Sendable () -> Bool = { true }, check: @escaping @Sendable (TestMac) -> Bool = { _ in true }, _ run: @escaping @Sendable (Int, TestMac, TestImage) -> Void) -> [Int] {
        let pool = Pool(wishes, places), group = DispatchGroup()
        for at in places.indices {
            group.enter()
            Thread.detachNewThread {
                while let (i, image) = pool.take(at, go) {
                    let good = check(places[at])
                    pool.took(i, by: at, good)
                    guard good else { break }
                    run(i, places[at], image)
                }
                group.leave()
            }
        }
        group.wait()
        return pool.left
    }

    private final class Pool: @unchecked Sendable {
        private let gate = NSCondition(), wishes: [TestWish], places: [TestMac]
        /// Wishes that nobody has yet, and those whose Mac is being asked.
        private var free: Set<Int>, asked: Set<Int> = [], there: Set<Int>
        init(_ wishes: [TestWish], _ places: [TestMac]) { self.wishes = wishes; self.places = places; free = Set(wishes.indices); there = Set(places.indices) }
        var left: [Int] { gate.withLock { free.sorted() } }

        private func image(_ wish: Int, _ place: Int) -> TestImage? { wishes[wish].image(places[place].images) }

        func take(_ at: Int, _ go: () -> Bool) -> (Int, TestImage)? {
            gate.lock(); defer { gate.unlock() }
            while go() {
                let mine = free.filter { image($0, at) != nil }
                if let i = mine.min(by: { a, b in (others(a), a) < (others(b), b) }) { free.remove(i); asked.insert(i); return (i, image(i, at)!) }
                // It may come back when that Mac does not answer.
                guard asked.contains(where: { image($0, at) != nil }) else { return nil }
                gate.wait()
            }
            return nil
        }
        private func others(_ wish: Int) -> Int { there.filter { image(wish, $0) != nil }.count }

        func took(_ i: Int, by at: Int, _ good: Bool) {
            gate.withLock { asked.remove(i); if !good { free.insert(i); there.remove(at) }; gate.broadcast() }
        }
    }
}
