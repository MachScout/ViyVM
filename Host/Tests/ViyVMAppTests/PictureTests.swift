import AppKit
import SwiftUI
import Testing
import ViyImageBuilder
import ViyCore
import ViyProtocol
@testable import ViyVMApp

/// Draws the views with made-up machines, off the screen. With VIY_PICTURES=<folder> the pictures are kept for looking at.
@Suite(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "windows can only be drawn in the session of a user who is logged in")) @MainActor struct PictureTests {
    /// The views are put up all together and then drawn, so that waiting for them is needed only once.
    private final class Wall { var pictures: [(name: String, host: NSView, window: NSWindow)] = [] }

    private func hang(_ name: String, _ size: NSSize, dark: Bool, _ view: some View, on wall: Wall) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); window.contentView = host
        host.layoutSubtreeIfNeeded()
        wall.pictures.append((name, host, window))
    }

    private func draw(_ wall: Wall) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        for (name, host, _) in wall.pictures {
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            #expect(rep.pixelsWide > 0)
            if let folder = ProcessInfo.processInfo.environment["VIY_PICTURES"] { try rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "app-\(name).png")) }
        }
    }

    private var sample: Machines {
        var shown = Machine(name: "demo", state: .guestReady, os: "27.3.1", udid: "0000FE00-1122334455667788", origin: "macos-27-tools"); shown.windowShown = true; shown.network = NetworkRules(); shown.network!.offline = true
        var mine = shown; mine.name = "agent-tests"; mine.windowShown = false; mine.personInControl = true
        var saved = Machine(name: "in-the-middle", state: .saved, os: "27.3.1", udid: "0000FE00-1122334455667788"); saved.savedAt = Date(timeIntervalSince1970: 1_798_000_000)
        return Machines(list: [shown, mine, Machine(name: "booting", state: .running, os: "13.6"), Machine(name: "ventura-test", state: .stopped, os: "13.6"), saved, Machine(name: "new-one", state: .stopped),
                               Machine(name: "next", state: .failed, os: "27.3.1", error: ViyError(.vmFailed, "The VM did not start: the disk can't be opened.", hint: "See run.log"))],
                        images: [ImageItem(name: "macos-27-tools", os: "27.3.1", udid: "0000FE00-1122334455667788"), ImageItem(name: "ventura-13.6-tools", os: "13.6")])
    }

    /// What a window of the network shows after a minute with a browser.
    private var network: (NetworkLines, NetworkStatus) {
        func at(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_798_000_000 + s) }
        func tcp(_ id: Int, _ s: Double, _ app: String?, _ host: String?, _ address: String, port: Int = 443, _ state: NetworkConnection.State, _ sent: Int = 0, _ received: Int = 0, proto: String = "tcp") -> NetworkConnection {
            NetworkConnection(id: id, proto: proto, host: host, address: address, port: port, app: app.map { AppInfo(pid: 5, name: $0) }, began: at(s), connect: state == .open ? 23 : nil, state: state, sent: sent, received: received)
        }
        func dns(_ id: Int, _ s: Double, _ name: String, _ type: String = "A", _ result: String = "ok", _ answers: [String] = [], byRule: Bool = false) -> NetworkLookup { NetworkLookup(id: id, name: name, type: type, began: at(s), took: result == "waiting" ? nil : 18, result: result, answers: answers, byRule: byRule) }
        let connections = [tcp(3, 1, "Safari", "www.example.com", "93.184.216.34", .open, 4_300, 182_000), tcp(6, 2, "Safari", "ads.example.net", "198.51.100.7", .blocked), tcp(7, 3, "Mail", "imap.example.org", "192.0.2.25", port: 993, .closed, 2_100, 48_700_000),
                           tcp(9, 5, "curl", "api.example.net", "192.0.2.80", port: 8080, .refused, 320), tcp(11, 7, nil, nil, "2001:db8::8a2e:370:7334", .noAnswer), tcp(12, 8, "softwareupdated", "a-very-long-name-of-a-server-for-updates.cdn.example.com", "203.0.113.9", .reset, 900, 12_000_000), tcp(13, 9, "Safari", "www.example.com", "93.184.216.34", .connecting, proto: "udp")]
        let lookups = [dns(1, 0, "www.example.com", "A", "ok", ["93.184.216.34"]), dns(2, 0, "www.example.com", "AAAA", "ok", ["2606:2800:220:1:248:1893:25c8:1946"]), dns(4, 2, "ads.example.net", "A", "not_found", byRule: true), dns(14, 9, "api.example.net", "A", "ok", ["10.0.0.5"], byRule: true), dns(5, 2, "ads.example.net", "HTTPS", "failed"), dns(8, 4, "api.example.net", "A", "ok", ["192.0.2.80", "192.0.2.81", "192.0.2.82"]), dns(10, 6, "slow.example.org", "A", "waiting")]
        var rules = NetworkRules(); rules.delay = 250; rules.loss = 0.5; rules.down = 4000; rules.up = 1000; rules.dnsDelay = 0; rules.forcePlainDNS = true
        rules.block = [BlockRule(host: "ads.example.net"), BlockRule(host: "*.a-very-long-name-of-a-server-for-updates.example.com", port: 443, how: .drop), BlockRule(host: "10.0.0.0/8")]
        rules.dns = [DNSRule(name: "api.example.net", answer: .addresses, addresses: ["10.0.0.5", "10.0.0.6"]), DNSRule(name: "*.tracker.example.net", answer: .notFound)]
        let capture = NetworkCapture(path: "/tmp/demo 2026-12-26 14-03-22.pcap", packets: 4_812, bytes: 3_400_000)
        return (NetworkLines(NetworkLogPage(connections: connections, lookups: lookups, cursor: "r-13", remaining: 0)), NetworkStatus(rules: rules, open: 3, lookups: 6, capture: capture, overflow: 12))
    }

    @Test(arguments: [Language.uk, .en]) func everyViewDraws(_ language: Language) throws { try Speech.test(in: language) {
        let m = sample, wall = Wall()
        @MainActor func draw(_ name: String, _ size: NSSize, dark: Bool = false, _ view: some View) throws { hang("\(name)-\(language.rawValue)", size, dark: dark, view, on: wall) }
        try draw("main", NSSize(width: 820, height: 440), MachinesView(desk: Desk(m)))
        try draw("main-dark", NSSize(width: 820, height: 440), dark: true, MachinesView(desk: Desk(m)))
        try draw("empty", NSSize(width: 820, height: 440), MachinesView(desk: Desk(Machines(list: [], images: []))))
        try draw("create", NSSize(width: 480, height: 480), CreateSheet(machines: m, sheet: .constant(.create)))
        try draw("copy", NSSize(width: 480, height: 420), NameSheet(machines: m, kind: .copy("ventura-test")))
        try draw("copy-saved", NSSize(width: 480, height: 520), NameSheet(machines: m, kind: .copy("in-the-middle")))
        try draw("image-saved", NSSize(width: 480, height: 320), NameSheet(machines: m, kind: .image("in-the-middle")))
        let builds = [BuildItem(name: "ventura-new", stage: .install, progress: 0.43, runs: true), BuildItem(name: "macos-next", stage: .firstStart, error: ViyError(.timeout, "This screen is not known. The screen is in /tmp/build.png. On it: Something New | Continue"), runs: false)]
        var making = [BuildItem(name: "sequoia", stage: .install, progress: 0.43, runs: true), BuildItem(name: "tahoe", stage: .ipsw, error: ViyError(.internalError, "The download stopped at 12%."), runs: false)]
        for i in making.indices { making[i].machine = true }
        var fresh = Machine(name: "sonoma", state: .stopped, os: "14.6.1"); fresh.needsSetup = true
        try draw("main-new", NSSize(width: 820, height: 440), MachinesView(desk: Desk(Machines(list: [m.list[0], fresh] + making.map(Machine.init), images: m.images, builds: making))))
        let building = Machines(list: m.list, images: m.images, builds: builds)
        try draw("images", NSSize(width: 560, height: 420), ImagesSheet(machines: building, sheet: .constant(.images)))
        try draw("building", NSSize(width: 820, height: 440), MachinesView(desk: Desk(building)))
        try draw("create-clean", NSSize(width: 520, height: 1180), CreateSheet(machines: m, sheet: .constant(nil), from: .clean, open: true, height: 1180))
        try draw("create-image", NSSize(width: 520, height: 800), CreateSheet(machines: m, sheet: .constant(nil), from: .image, open: true, height: 800))
        try draw("build", NSSize(width: 520, height: 640), BuildSheet(machines: Machines(list: [], images: m.images), sheet: .constant(.build)))
        try draw("details", NSSize(width: 560, height: 430), DetailsSheet(machines: m, id: "demo"))
        try draw("failed", NSSize(width: 560, height: 560), DetailsSheet(machines: m, id: "next"))
        var far = Machine(name: "on-the-disk", state: .stopped, os: "27.3.1", error: ViyError(.vmNotFound, "\"on-the-disk\" is in /Volumes/Work/Machines, which is not there now.", hint: "Connect the disk with this folder.")); far.trouble = .away; far.folder = "/Volumes/Work/Machines"
        var twice = Machine(name: "demo", state: .stopped, error: ViyError(.vmExists, "Another VM is called \"demo\" too.")); twice.trouble = .nameTaken; twice.folder = "/Volumes/T7/Machines"
        let places = [Place(url: URL(filePath: "/Users/me/ViyVM/vms"), main: true), Place(url: URL(filePath: "/Volumes/T7/Machines")), Place(url: URL(filePath: "/Volumes/Work/Machines"), connected: false)]
        let spread = Machines(list: m.list + [twice, far], images: m.images, places: places, transfer: Transfer(name: "ventura-test", source: "ventura-test", moving: true, share: 0.34))
        try draw("folders", NSSize(width: 820, height: 480), MachinesView(desk: Desk(spread)))
        try draw("away", NSSize(width: 560, height: 560), DetailsSheet(machines: spread, id: far.id))
        try draw("move", NSSize(width: 480, height: 260), MoveSheet(machines: spread, name: "ventura-test"))
        try draw("copy-folder", NSSize(width: 480, height: 500), NameSheet(machines: spread, kind: .copy("ventura-test")))
        try draw("settings-folders", NSSize(width: 540, height: 460), GeneralSettings(machines: spread))
        var bundle = VMBundle(url: URL(filePath: "/tmp/ventura-test"), config: VMConfig(hardwareModel: Data(), machineIdentifier: Data(), macAddress: "5a:94:ef:01:02:03", cpuCount: 4, cpuCountMin: 2, memorySize: 8 << 30, memorySizeMin: 4 << 30), meta: VMMeta())
        bundle.meta.extras = VMExtras(); bundle.meta.extras?.shares = [SharedFolder(name: "tmp", path: "/tmp", writable: true), SharedFolder(name: "Projects", path: "/Volumes/Work/Projects")]; bundle.meta.extras?.network = .control
        var set = Configured(bundle); set.diskSize = 64_000_000_000; set.diskTaken = 16_200_000_000
        var kept = set; kept.saved = true; kept.settings.shares = []; kept.canGrow = true
        try draw("config", NSSize(width: 520, height: 800), ConfigSheet(machines: m, name: "ventura-test", now: set))
        try draw("config-saved", NSSize(width: 520, height: 700), ConfigSheet(machines: m, name: "in-the-middle", now: kept))
        try draw("config-running", NSSize(width: 520, height: 700), ConfigSheet(machines: m, name: "demo", now: kept))
        try draw("grow", NSSize(width: 440, height: 340), GrowSheet(now: kept, size: .constant(100)) {})
        let beta = MacOffer(label: "b", title: "macOS 27.4 Beta", version: "27.4", build: "26D5036l", size: 8_000_000_000, beta: true), next = MacOffer(label: "r", title: "macOS Tahoe 26.5", version: "26.5", build: "25F84", size: 4_200_000_000, beta: false), had = MacBuild(version: "26.4", build: "25E10")
        let offered = UpdateStatus(now: had, channel: UpdateChannel(kind: .beta, macos: 27), offers: [beta, next])
        #expect(UpdateSheet.offers(UpdateStatus(now: had, channel: offered.channel, offers: [beta, next, next])).count == 2)
        try draw("update", NSSize(width: 520, height: 560), UpdateSheet(machines: m, name: "demo", status: offered))
        try draw("update-none", NSSize(width: 520, height: 560), UpdateSheet(machines: m, name: "demo", status: UpdateStatus(now: MacBuild(version: "27.4", build: "26D5036l"), channel: .init(kind: .release), offers: [])))
        for p in [UpdateProgress(phase: .downloading, from: had, offer: beta, percent: 98, note: "About 5 minutes remaining", seconds: 430).at(2800), .init(phase: .failed, from: had, offer: beta, error: ViyError(.updateFailed, "macOS says: Unable to download", hint: "Try again."))] {
            var s = offered; s.progress = p
            try draw("update-\(p.phase.rawValue)", NSSize(width: 520, height: 700), UpdateSheet(machines: m, name: "demo", status: s))
        }
        let accounts = Accounts.sample()
        try draw("passwords", NSSize(width: 700, height: 460), PasswordsView(accounts: accounts, selection: "onedrive"))
        try draw("passwords-none", NSSize(width: 700, height: 420), PasswordsView(accounts: Accounts([]) { _, _ in Data("[]".utf8) }))
        try draw("account-new", NSSize(width: 480, height: 400), AccountSheet(accounts: accounts, account: nil) { _ in })
        try draw("account-edit", NSSize(width: 480, height: 460), AccountSheet(accounts: accounts, account: CredentialSummary(account: "macos:ventura-13.6", fields: ["login", "password", "totp", "pin"], allowVisible: true)) { _ in })
        try draw("settings-general", NSSize(width: 540, height: 300), GeneralSettings(machines: m))
        try draw("settings-new", NSSize(width: 540, height: 340), NewMachineSettings())
        var rules = Policy(.careful); rules.folders = ["/Users/me/Projects"]; rules.accounts = ["bank": .deny]; rules.untilStop = [ViyCore.Grant(.network)]; rules.always = [ViyCore.Grant(.root), ViyCore.Grant(.files, "read /Users/me/Downloads/Tool.dmg")]
        try draw("rules", NSSize(width: 540, height: 1300), RulesSheet(name: "demo", policy: rules, accounts: ["bank", "mail"]))
        // The sheet scrolls, and the answers of the person are at its end.
        try draw("rules-whole", NSSize(width: 540, height: 1250), RulesForm(name: "demo", policy: rules, accounts: ["bank", "mail"]))
        try draw("rules-new", NSSize(width: 540, height: 900), RulesForm(name: nil, policy: Policy(.looking)))
        let asks = Questions([Question(vm: "demo", client: "mcp-4711", program: "claude-code 2.1", kind: .root, details: "installer -pkg /tmp/Tool.pkg -target /"), Question(vm: "demo", client: "mcp-4711", kind: .network, details: "x")])
        try draw("main-question", NSSize(width: 820, height: 440), MachinesView(desk: Desk(m, questions: asks)))
        let panel = QuestionPanel(); panel.update(asks.open)
        @MainActor func buttons(_ v: NSView) -> [NSButton] { v.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons($0) } }
        #expect(buttons(panel.view).count == 4)
        for b in buttons(panel.view) { #expect(b.frame.width >= b.intrinsicContentSize.width && b.convert(b.bounds, to: panel.view).minX >= 0, "\(b.title) does not fit") }
        try draw("question", NSSize(width: 600, height: 260), Shown(view: panel.view))
        try draw("settings-agents", NSSize(width: 540, height: 260), AgentSettings())
        let (lines, ruled) = network
        for dark in [false, true] { try draw("network" + (dark ? "-dark" : ""), NSSize(width: 1280, height: 700), dark: dark, NetworkWindow(desk: Desk(m), watch: NetworkWatch("demo", .on, status: ruled, lines: lines))) }
        var quiet = NetworkStatus(rules: NetworkRules(), open: 0, lookups: 0); quiet.oldTools = true
        try draw("network-small", NSSize(width: 860, height: 420), NetworkWindow(desk: Desk(m), watch: NetworkWatch("demo", .on, status: quiet)))
        var ended = ruled; ended.capture = nil; ended.rules.offline = true
        try draw("network-rules", NSSize(width: NetworkWindow.paneWidth, height: 1500), NetworkPane(watch: NetworkWatch("demo", .on, recorded: ruled.capture), status: ended))
        try draw("network-over", NSSize(width: 1280, height: 700), NetworkWindow(desk: Desk(m), watch: NetworkWatch("demo", .off, lines: lines, recorded: ruled.capture)))
        for (name, phase, mode) in [("off", .off, .control), ("off-usual", .off, .usual), ("running-usual", .withoutControl, .usual), ("gone", .gone, .usual)] as [(String, NetworkWatch.Phase, NetworkMode)] {
            try draw("network-\(name)", NSSize(width: 860, height: 420), NetworkWindow(desk: Desk(m), watch: NetworkWatch("demo", phase, mode: mode)))
        }
        let watch = NetworkWatch("demo", .on, status: ruled)
        try draw("network-block", NSSize(width: 460, height: 420), NetworkRuleSheet(watch: watch, editing: .block(BlockRule(host: "ads.example.net"), isNew: true)))
        try draw("network-block-bad", NSSize(width: 460, height: 460), NetworkRuleSheet(watch: watch, editing: .block(ruled.rules.block[1], isNew: false), problem: "\"https://api.example.net/v1\" is no server name and no address.\nExamples: api.example.com, *.example.com, 93.184.216.34, 10.0.0.0/8"))
        try draw("network-answer", NSSize(width: 460, height: 460), NetworkRuleSheet(watch: watch, editing: .dns(ruled.rules.dns[0], isNew: false)))
        try draw("network-answer-new", NSSize(width: 460, height: 400), NetworkRuleSheet(watch: watch, editing: .dns(DNSRule(name: "", answer: .notFound), isNew: true)))
        try self.draw(wall)
    } }
}

/// A view of AppKit among the others.
private struct Shown: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ v: NSView, context: Context) {}
}
