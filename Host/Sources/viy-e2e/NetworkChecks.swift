import Foundation
import ViyCore
import ViyProtocol

/// Network control in a real guest: the log, every rule, packets on the disk, and a saved VM.
func networkChecks(_ home: Home, _ image: String) throws {
    try withVM(LiveVM(home: home, image: image, name: LiveVM.name("net", image))) { vm in
        func ask<T: Decodable>(_ method: String, _ p: some Encodable = JSONValue.object([:]), _ timeout: Double = 30) throws -> T { try vm.client.call(method, JSONValue(encoding: p), timeout: timeout).result.decode() }
        @discardableResult func rules(_ f: (inout NetworkChange) -> Void) throws -> NetworkStatus { var c = NetworkChange(); c.reset = true; f(&c); return try ask("vm.net_set", c) }
        func need(_ ok: Bool, _ what: String) throws { guard ok else { throw Failure(what) }; vm.log(what) }
        /// Exit code of curl, seconds until connected, bytes a second, code of HTTP.
        func curl(_ url: String, _ more: String = "") throws -> (exit: Int32, connect: Double, speed: Double, code: Int, took: Double) {
            let t = Date(), r = try vm.sh("curl -s -m 12 -o /dev/null -w '%{time_connect} %{speed_download} %{http_code}' \(more) '\(url)'")
            let n = r.output.split(separator: " ").compactMap { Double($0) }
            guard n.count == 3 else { throw Failure("curl said: \(r.output) \(r.errors)") }
            return (r.status, n[0], n[1], Int(n[2]), Date().timeIntervalSince(t))
        }
        func log(_ host: String, _ kind: NetworkLogRequest.Kind) throws -> NetworkLogPage { try ask("vm.net_log", NetworkLogRequest(kind: kind, host: host)) }
        /// Never asked before, so nothing remembers an answer.
        func fresh() -> String { "t\(Int.random(in: 100_000...999_999)).viy-check.com" }
        /// 60 MB of a file that Apple gives everybody. A server made for measuring gave this Mac itself 81, 41, 15 and 0 MB/s one after another.
        /// One slow answer of the internet says nothing about the relay, so it is the best of two, and only whole ones count.
        func speed() throws -> Double {
            let file = "https://updates.cdn-apple.com/2023FallFCS/fullrestores/042-55833/C0830847-A2F8-458F-B680-967991820931/UniversalMac_13.6_22G120_Restore.ipsw"
            return try (0..<2).map { _ in
                let r = try curl(file, "-r 0-59999999")
                guard r.exit == 0, r.code == 206 else { throw Failure("the file for the speed did not come: curl \(r.exit), HTTP \(r.code), \(Int(r.speed / 1e6)) MB/s") }
                return r.speed
            }.max()!
        }

        // Without the option nothing is different.
        try vm.start(waitForGuest: true)
        try vm.client.call("vm.update_tools", ["path": Programs.guestTools.path], timeout: 240)
        do { let _: NetworkStatus = try ask("vm.net"); throw Failure("a VM without network control has it") } catch let e as ViyError where e.code == .networkControlOff { vm.log("without the option: \(e.message)") }
        // With and without control macOS 13 sometimes has no address yet when its user is there.
        func online() throws { _ = try vm.until("network", 15) { try curl("https://www.apple.com").code == 200 ? true : nil } }
        try online(); try need(vm.status().network == nil, "the usual network works")
        let plain = try speed()
        try vm.stop()

        try vm.start(waitForGuest: true, network: true)
        try need(vm.status().network == NetworkRules(), "with the option the state has rules")
        try online(); vm.log("HTTPS works through the relay")
        // The server's last packet comes a moment after curl is gone.
        let c = try vm.until("the end of the connection", 5) { try log("www.apple.com", .connections).connections.last { $0.state == .closed && $0.app?.name == "curl" } }
        try need(c.host == "www.apple.com" && c.received > 1000, "the log: \(c.line)")
        try need(log("www.apple.com", .lookups).lookups.contains { $0.result == "ok" && !$0.answers.isEmpty }, "the question to DNS is in the log")
        let relayed = try speed()
        try need(relayed > plain * 0.5, String(format: "speed: %.0f MB/s with the relay, %.0f without", relayed / 1e6, plain / 1e6))

        // An application of Apple's newer network code, and waiting for its connection.
        let before: NetworkLogPage = try ask("vm.net_log", NetworkLogRequest(limit: 1))
        guard try vm.sh("open -a Safari https://www.wikipedia.org").status == 0 else { throw Failure("Safari did not open") }
        let w: WaitResult = try ask("vm.wait_for", WaitRequest(conditions: [.init(.connection, host: "www.wikipedia.org"), .init(.lookup, host: "*.wikipedia.org")], timeout: 40, networkSince: before.cursor), 60)
        try need(w.satisfied, "waited for the connection of Safari, \(w.seconds) s")
        let s = try vm.until("Safari in the log", 10) { try log("www.wikipedia.org", .connections).connections.first { $0.app != nil } }
        try need(s.app?.name == "Safari", "its application: \(s.line)")

        // DNS.
        let web = try vm.until("an address", 10) { try log("*.apple.com", .lookups).lookups.last { $0.name == "www.apple.com" && $0.type == "A" }?.answers.last }
        let own = fresh(), none = fresh(), refused = fresh(), silent = fresh()
        try rules { $0.dns = [.init(name: own, answer: .addresses, addresses: [web]), .init(name: none, answer: .notFound), .init(name: refused, answer: .refused), .init(name: silent, answer: .none)] }
        let r = try curl("http://\(own)")
        try need(r.exit == 0 && r.code > 0, "a name led to \(web), HTTP \(r.code)")
        for (n, why) in [(none, "no such name"), (refused, "refused")] { let r = try curl("http://\(n)"); try need(r.exit == 6 && r.took < 8, "\(why): curl ended with \(r.exit) after \(String(format: "%.1f", r.took)) s") }
        let q = try curl("http://\(silent)", "--connect-timeout 4"); try need(q.exit == 28 || q.exit == 6, "silence of DNS: curl ended with \(q.exit)")
        try need(log(none, .lookups).lookups.allSatisfy(\.byRule), "the log says that a rule answered")

        // Servers.
        try rules { $0.block = [.init(host: "www.apple.com")] }
        let b = try curl("https://www.apple.com"); try need([7, 35].contains(b.exit) && b.took < 4, "refused by name: \(b.exit)")
        // The address alone is known to nobody but the name in TLS.
        let t = try curl("https://www.apple.com", "--resolve www.apple.com:443:\(web)"); try need([7, 35].contains(t.exit), "refused by the name in TLS: \(t.exit)")
        try need(curl("https://example.com").code == 200, "other servers go on")
        try rules { $0.block = [.init(host: "www.apple.com", how: .drop)] }
        let d = try curl("https://www.apple.com", "--connect-timeout 3"); try need(d.exit == 28, "silence: \(d.exit)")

        // An address is closed for every port, but the router of the VM still answers.
        func dig(_ server: String) throws -> Int32 { try vm.sh("dig +time=2 +tries=2 \(server) example.com > /dev/null").status }
        try rules { _ in }
        try need(dig("@1.1.1.1") == 0, "a DNS server outside answers")
        try rules { $0.block = [.init(host: "0.0.0.0/0", how: .drop)] }
        try need(dig("@1.1.1.1") != 0, "with all addresses blocked it does not")
        try need(dig("") == 0, "the router of the VM does")

        // A bad line. The time to connect is one way there and one back.
        try rules { $0.delay = 200 }
        let slow = try curl("https://\(web)", "-k --connect-timeout 10").connect; try need((0.4...0.75).contains(slow), String(format: "delay of 200 ms each way: connected in %.0f ms", slow * 1000))
        try rules { $0.down = 4000 }
        // The limit is for the whole VM, and macOS 27 downloads things of its own.
        func received() throws -> Int { try (ask("vm.net_log", NetworkLogRequest(kind: .connections, limit: 1000)) as NetworkLogPage).connections.reduce(0) { $0 + $1.received } }
        let start = try received(), clock = Date(), own1 = try curl("https://speed.cloudflare.com/__down?bytes=3000000").speed
        let all = Double(try received() - start) / Date().timeIntervalSince(clock)
        try need((350_000...520_000).contains(all) && own1 < 520_000, String(format: "limit of 4000 kbit/s: %.0f kbit/s for all, %.0f for curl", all * 8 / 1000, own1 * 8 / 1000))
        try rules { $0.loss = 100 }; try need(curl("https://\(web)", "-k --connect-timeout 2").exit == 28, "all packets lost")
        try rules { $0.preset = .threeG }; // Slow, because downloads of macOS 27 itself take their part.
        try need(vm.sh("curl -s -m 60 -r 0-1000 -o /dev/null https://www.apple.com", timeout: 65).status == 0, "3G works")
        try rules { $0.offline = true }
        try need(curl("https://\(web)", "-k --connect-timeout 2").exit != 0 && vm.status().windows != nil, "offline: no network, but the guest tools answer")

        // Encrypted DNS.
        try rules { $0.forcePlainDNS = true }
        try need(curl("https://8.8.8.8/resolve?name=a.com").exit != 0 && curl("https://www.apple.com").code == 200, "encrypted DNS is closed, the rest works")

        // Packets.
        try rules { _ in }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(vm.name).pcap"); try? FileManager.default.removeItem(at: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let _: NetworkCapture = try ask("vm.net_capture_start", ["path": file.path])
        _ = try curl("http://example.com")
        let pcap: NetworkCapture = try ask("vm.net_capture_stop")
        let p = Process(), said = Pipe(); p.executableURL = URL(filePath: "/usr/sbin/tcpdump"); p.arguments = ["-nr", file.path, "tcp port 80"]; p.standardOutput = said; p.standardError = FileHandle.nullDevice
        try p.run(); let text = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        try need(text.contains("HTTP") && pcap.packets > 5, "tcpdump reads the \(pcap.packets) packets")

        // Saved with its rules; a copy has the control but not the rules.
        try rules { $0.delay = 200 }
        let copy = LiveVM.name("net2", image)
        try home.stop(vm.name, save: true); vm.disconnect()
        try? home.deleteVM(copy); try home.clone(vm.name, to: copy)
        defer { try? home.deleteVM(copy) }
        try need(VMBundle(url: home.bundleURL(.vms, copy)).meta.network == NetworkRules(), "a copy keeps the control, without rules")
        try vm.start(waitForGuest: true)
        let rulesAfter = try vm.status().network; try need(rulesAfter?.delay == 200, "its rules after going on: \(rulesAfter?.summary ?? "none")")
        // The guest asks for its address again, on some versions of macOS seconds after it is ready.
        try online()
        let late = try curl("https://\(web)", "-k"); try need(late.connect > 0.4, String(format: "goes on with its rules: connected in %.0f ms, curl ended with %d", late.connect * 1000, late.exit))
        try rules { _ in }; try need(curl("https://www.apple.com").code == 200, "and without them")
        let end: NetworkStatus = try ask("vm.net"); try need(end.overflow == 0, "packets lost by this Mac: \(end.overflow)")
        try vm.stop()
        do { try home.stop(vm.name, force: true) } catch {}
    }
}
