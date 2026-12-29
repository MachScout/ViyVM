import AppKit
import Foundation
import SwiftUI
import Testing
import ViyCore
import ViyProtocol
@testable import ViyVMApp

extension LiveTests {
    /// The window of the network with a real VM: what it shows, and what its menu and its buttons do in macOS there. Off the screen;
    /// with VIY_PICTURES=<folder> it is drawn on the way.
    @Test(.timeLimit(.minutes(15))) func theNetworkWindowWorks() async throws {
        let image = ProcessInfo.processInfo.environment["VIY_LIVE"]!, name = "test-app-net", home = Home.current()
        if home.names(.vms).contains(name) { try home.delete(.vms, name) }
        defer { try? home.stop(name, force: true); try? home.delete(.vms, name) }
        let w = NetworkWatch(name), view = NSHostingView(rootView: NetworkWindow(desk: Desk(Machines(list: [], images: [])), watch: w).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: -5000, y: 0, width: 1280, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = view; window.orderBack(nil)
        defer { window.close() }
        let began = ContinuousClock.now
        func say(_ s: String) { print("[+\(String(format: "%5.1f", began.duration(to: .now) / .seconds(1)))] \(s)") }
        @discardableResult func until(_ what: String, _ seconds: Double, _ check: () -> Bool) async throws -> Double {
            let began = ContinuousClock.now
            while !check() {
                try #require(began.duration(to: .now) / .seconds(1) < seconds, "\(what): not in \(seconds) s; \(w.phase) \(w.trouble ?? "") \(w.problem?.text ?? "") \(w.lines.all.suffix(5).map { "\($0.id) \($0.type) \($0.host ?? $0.address) \($0.state)" })")
                try await Task.sleep(for: .milliseconds(20))
            }
            let took = began.duration(to: .now) / .seconds(1)
            say("\(what): after \(String(format: "%.2f", took)) s"); return took
        }
        func draw(_ what: String) throws {
            guard let folder = ProcessInfo.processInfo.environment["VIY_PICTURES"], let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "live-network-\(what).png"))
        }
        /// macOS runs two VMs at a time, and others may have both places.
        func start(network: Bool, ready: Bool = false) async throws {
            while true {
                do { return try await blocking { try home.start(name, executable: Programs.viy, network: network, waitForGuest: ready) } } catch let e as ViyError where e.code == .vmLimit { try await Task.sleep(for: .milliseconds(500)) }
            }
        }
        func ask<T: Decodable & Sendable>(_ method: String, _ p: some Encodable & Sendable) async throws -> T { try await blocking { try VMClient(home: home, vm: name, clientId: "app-tests").call(method, JSONValue(encoding: p), timeout: 60).result.decode() } }
        func curl(_ url: String, _ more: String = "") async throws -> (exit: Int32, connect: Double, code: Int) {
            let r: ExecResult = try await ask("vm.exec", ExecRequest(shell: "curl -s -m 12 -o /dev/null -w '%{time_connect} %{http_code}' \(more) '\(url)'", timeout: 30)), n = r.output.split(separator: " ").compactMap { Double($0) }
            return (r.status, n.first ?? 0, Int(n.last ?? 0))
        }

        // Without control.
        try await until("there is no such machine", 5) { w.phase == .gone }
        try await blocking { _ = try home.clone(image, to: name) }
        try await until("it is off", 5) { w.phase == .off && w.mode == .usual }
        try await start(network: false)
        try await until("it runs without control", 5) { w.phase == .withoutControl }
        try draw("without")
        try await blocking { try home.stop(name, force: true) }

        // What it does is seen.
        try await start(network: true, ready: true)
        try await until("it is under control", 5) { w.phase == .on && w.status?.rules == NetworkRules() }
        while try await curl("https://example.com").code != 200 { try await Task.sleep(for: .milliseconds(300)) }
        let first = w.lines.all.last?.id ?? 0
        #expect(try await curl("https://example.com").code == 200)
        #expect(try await until("the request is in the list", 5) { w.lines.all.contains { $0.id > first && $0.host == "example.com" && $0.app == "curl" && $0.received ?? 0 > 500 && $0.sent ?? 0 > 100 && [.open, .closed].contains($0.state) } } < 2.5)
        func line(_ host: String, _ fits: (NetworkLine) -> Bool = { _ in true }) -> NetworkLine? { w.lines.all.last { $0.host == host && fits($0) } }
        let seen = try #require(line("example.com") { !$0.isLookup })
        say("\(seen.type) \(seen.app ?? "—") \(seen.host ?? "—") \(seen.place) \(seen.state), \(seen.sent ?? 0) and \(seen.received ?? 0) bytes")
        #expect(seen.place.hasSuffix(":443") && w.lines.all.contains { $0.isLookup && $0.host == "example.com" && $0.state == .found && !$0.address.isEmpty })
        try await Task.sleep(for: .milliseconds(300))
        try draw("requests")

        // What the terminal and agents set is here too.
        var theirs = NetworkChange(); theirs.block = [BlockRule(host: "example.org", port: 80), BlockRule(host: "example.com", port: 8443)]; theirs.dns = [DNSRule(name: "example.com", answer: .addresses, addresses: [seen.address])]
        let _: NetworkStatus = try await ask("vm.net_set", theirs)
        try await until("the rules of others", 3) { w.status?.rules.block.count == 2 && w.status?.rules.dns.count == 1 }

        // Blocked from its line, and taken back from there.
        let table = try #require(Self.find(NSTableView.self, in: view)), scroll = try #require(table.enclosingScrollView)
        func menu(_ l: NetworkLine) throws -> NSMenu {
            let row = try #require(w.shown.firstIndex { $0.id == l.id })
            table.scrollRowToVisible(row)
            let cell = table.frameOfCell(atColumn: 3, row: row), at = table.convert(NSPoint(x: cell.midX, y: cell.midY), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let menu = try #require(table.menu(for: event)); menu.update()
            say("menu: \(menu.items.map { $0.isSeparatorItem ? "—" : $0.title })")
            return menu
        }
        func choose(_ title: String, _ l: NetworkLine) throws { let m = try menu(l); m.performActionForItem(at: try #require(m.items.firstIndex { $0.title == title }, "\(title): \(m.items.map(\.title))")) }
        try choose(tr("Block “%1”…", "example.com"), seen)
        try await until("the sheet", 3) { w.editing == .block(BlockRule(host: "example.com"), isNew: true) && window.attachedSheet != nil }
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.attachedSheet!.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(window.attachedSheet!.performKeyEquivalent(with: key), "Return is Add")
        try await until("it is blocked", 15) { w.status?.rules.block.last == BlockRule(host: "example.com", how: .refuse) && w.editing == nil }
        #expect(w.status?.rules.block.count == 3 && w.status?.rules.dns.count == 1)
        #expect(try await [7, 35, 6].contains(curl("https://example.com").exit))
        try await until("the list says so", 3) { line("example.com") { !$0.isLookup }?.state == .blocked }
        try draw("blocked")
        try choose(tr("Unblock “%1”", "example.com"), try #require(line("example.com") { $0.state == .blocked }))
        try await until("it is taken back", 15) { w.status?.rules.block == theirs.block && w.status?.rules.dns == theirs.dns }
        #expect(try await curl("https://example.com").code == 200)

        // DNS, delay, no network.
        let own = "t\(Int.random(in: 100_000...999_999)).viy-check.com"
        #expect(await w.change(try #require(NetworkRuleSheet.change(.dns(DNSRule(name: "", answer: .none), isNew: true), host: "*.viy-check.com", answer: .notFound))) == nil)
        #expect(try await curl("http://\(own)").exit == 6)
        try await until("the rule answered", 3) { line(own)?.state == .notFound && line(own)?.byRule == true }
        #expect(await w.change { _ in var c = NetworkChange(); c.block = [BlockRule(host: "https://x/y")]; return c }?.contains("no server name") == true)
        for (what, change, check) in [("delay", { $0.delay = 200 }, { let c = try await curl("https://\(seen.address)", "-k"); return c.connect > 0.4 && c.connect < 1 }), ("no network", { $0.delay = 0; $0.offline = true }, { try await curl("https://\(seen.address)", "-k --connect-timeout 2").exit != 0 }), ("and back", { $0.offline = false }, { try await curl("https://\(seen.address)", "-k").connect < 0.4 })] as [(String, (inout NetworkChange) -> Void, () async throws -> Bool)] {
            let t = ContinuousClock.now
            #expect(await w.apply(change)); say("\(what): changed in \(t.duration(to: .now))")
            #expect(try await check(), "\(what)")
        }
        #expect(w.status?.rules.dns.count == 2 && w.problem == nil)

        // Packets.
        w.record(); try await until("it records", 5) { w.status?.capture != nil }
        _ = try await curl("http://example.com")
        try await until("packets are counted", 3) { w.status?.capture?.packets ?? 0 > 5 }
        w.stopRecording(); try await until("the file is there", 5) { w.recorded != nil }
        let file = try #require(w.recorded?.path), p = Process(), said = Pipe()
        defer { try? FileManager.default.removeItem(atPath: file) }
        p.executableURL = URL(filePath: "/usr/sbin/tcpdump"); p.arguments = ["-nr", file, "tcp port 80"]; p.standardOutput = said; p.standardError = FileHandle.nullDevice
        try p.run(); let text = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        #expect(text.contains("HTTP") && URL(filePath: file).lastPathComponent.hasPrefix(name)); say("\(file): \(w.recorded!.packets) packets")

        // Many lines: the main thread goes on, the end stays in sight, and who reads further up keeps their place. The menus have moved the
        // list, so first back to its end.
        var longest = 0.0, last = 0.0
        let timer = Timer(timeInterval: 0.005, repeats: true) { _ in MainActor.assumeIsolated { let now = ProcessInfo.processInfo.systemUptime; if last > 0 { longest = max(longest, now - last) }; last = now } }
        RunLoop.main.add(timer, forMode: .common); defer { timer.invalidate() }
        func flood(_ n: Int) async throws { let _: ExecResult = try await ask("vm.exec", ExecRequest(shell: "for i in $(jot \(n)); do echo t$i-$RANDOM.viy-check.com; done > /tmp/names; dig +tries=1 +time=1 +noall -f /tmp/names", timeout: 50)) }
        func isAtEnd() -> Bool { scroll.documentVisibleRect.maxY >= table.frame.height - 20 }
        table.scrollRowToVisible(table.numberOfRows - 1)
        try await flood(NetworkLines.most + 200)
        try await until("the list is full", 5) { w.lines.all.count == NetworkLines.most && table.numberOfRows == NetworkLines.most && w.lines.all.filter { $0.host?.hasSuffix(".viy-check.com") == true }.count > NetworkLines.most - 500 }
        try await Task.sleep(for: .milliseconds(1200))
        say("longest pause of the window: \(Int(longest * 1000)) ms")
        #expect(isAtEnd() && w.shown.count == NetworkLines.most)
        try draw("full")
        table.scrollRowToVisible(100); try await Task.sleep(for: .milliseconds(100))
        func top() -> Int { w.shown[table.rows(in: table.visibleRect).location].id }
        let place = top(); last = 0; longest = 0
        try await flood(50); try await Task.sleep(for: .milliseconds(1500))
        #expect(top() == place && !isAtEnd() && w.shown.count > NetworkLines.most + 40)
        w.text = "viy-check"; try await Task.sleep(for: .milliseconds(300)); w.text = "example.com"; try await until("the filter", 3) { table.numberOfRows == w.shown.count && w.shown.count < 100 }
        say("longest pause while the list was scrolled and filtered: \(Int(longest * 1000)) ms")
        w.text = ""; w.clear(); try await until("cleared", 3) { table.numberOfRows < 50 }

        // The lines stay when it is off, and begin anew.
        _ = try await curl("https://example.com"); try await until("a last request", 3) { line("example.com") != nil }
        try await blocking { try home.stop(name, force: true) }
        try await until("it is off again", 5) { w.phase == .off && w.status == nil }
        #expect(line("example.com") != nil && w.recorded?.path == file)
        try await Task.sleep(for: .milliseconds(300)); try draw("over")
        try await start(network: true)
        try await until("it runs again", 5) { w.phase == .on }
        #expect(line("example.com") == nil && w.status?.rules == NetworkRules())
    }

    static func find<V: NSView>(_ type: V.Type, in v: NSView, _ fits: (V) -> Bool = { _ in true }) -> V? {
        if let v = v as? V, fits(v) { return v }
        for s in v.subviews { if let f = find(type, in: s, fits) { return f } }
        return nil
    }
}
