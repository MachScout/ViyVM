import Testing
import ViyTest

extension Firewall {
    @Suite struct Alerts {
        let vm = VM.current
        let lulu: LuLu, server: Server
        init() async throws { lulu = try await .ready(); server = try await .start() }

        @Test("TC-02: Block for the whole program")
        func block() async throws {
            let curl = try await Program.curl(), request = try await curl.ask(server.url)
            let alert = try await lulu.alert(for: request)
            try await alert.target.expect(.value(containing: "is connecting to \(server.address)"))
            #expect(try await request.outcome(within: 1) == nil, "the connection has to wait for the answer")
            try await alert.block()
            #expect(try await request.outcome() == .refused)
            #expect(try await curl.get(server.url) == .refused)
            #expect(try await curl.get("http://1.1.1.1") == .refused)
            #expect(try await curl.get("https://example.com") == .refused)
            try await lulu.expectNoAlert()
        }

        @Test("TC-03: details and options")
        func details() async throws {
            let curl = try await Program.curl(), request = try await curl.ask(server.url)
            let alert = try await lulu.alert(for: request), window = alert.window
            try await alert.showOptions(false)
            try await window.popUpButton().expect(.gone)
            try await alert.showOptions()

            let pid = try await vm.sh("pgrep -x \(curl.name)")
            try await window.text(pid).expect(.exists)
            try await window.text(containing: server.url).expect(.exists)
            try await window.text(server.address).expect(.exists)
            try await window.text("\(Server.port) (TCP)").expect(.exists)
            try await window.textArea(containing: "Process Path").expect(.value(containing: "viy-lulu/\(curl.name)"))
            try await window.textArea(containing: "Reverse Domain").expect(.exists)
            try await window.text(containing: "Time stamp: ").expect(.exists)
            for button in ["Always", "Process lifetime", "Once", "Expires in:"] { try await window.radioButton(button).expect(.exists) }
            for field in ["HH", "mm"] { try await window.textField(field).expect(.exists) }

            try await window.popUpButton().click()
            for scope in ["Process", "Process + Kids", "Remote Endpoint"] { try await vm.menuItem(scope).expect(.exists) }
            try await vm.keys("escape")
            try await alert.block(lasts: .once)
        }

        @Test("TC-04: signature, ancestors and VirusTotal")
        func aboutTheProgram() async throws {
            let curl = try await Program.curl(), request = try await curl.ask(server.url)
            let alert = try await lulu.alert(for: request)
            try await alert.signing.click()
            try await lulu.app.text("\(curl.name) is validly signed").expect(.exists)
            try await lulu.app.text("test.\(curl.name) signed by 3rd-party/ad hoc").expect(.exists)
            try await alert.signing.click()
            try await lulu.app.text("\(curl.name) is validly signed").expect(.gone)

            try await alert.ancestors.click()
            func ancestor(_ start: String) -> Element { lulu.app.element(.textField, where: { $0.text?.hasPrefix(start) == true }) }
            try await ancestor("launchd (pid: 1)").expect(.exists)
            try await ancestor("\(curl.name) (pid: ").expect(.exists)
            try await alert.ancestors.click()
            try await ancestor("launchd (pid: 1)").expect(.gone)

            // The page itself is somebody else's; what LuLu has to get right is its address.
            let hash = try await vm.sh("shasum -a 256 '\(curl.path)' | cut -d ' ' -f 1")
            try await alert.virusTotal.click()
            let safari = vm.app(id: "com.apple.Safari")
            try await safari.expect(.running, within: 30)
            try await safari.element(.textField, where: { $0.text?.contains(hash) == true || $0.text?.contains("virustotal.com") == true }).first.expect(.exists, within: 30)
            try await safari.kill()
            try await alert.block(lasts: .once)
        }

        /// The one alert that needs the internet: only a name can have several addresses.
        @Test("TC-05: Allow for one remote endpoint")
        func endpoint() async throws {
            let curl = try await Program.curl(), request = try await curl.ask("https://example.com")
            try await lulu.alert(for: request).allow(.endpoint)
            #expect(try await request.outcome() == .passed)
            #expect(try await curl.get("https://example.com") == .passed)

            let other = try await curl.ask(server.url)
            try await lulu.alert(for: other).block(.endpoint)
            #expect(try await other.outcome() == .refused)
            #expect(try await curl.get("https://example.com") == .passed)
        }

        @Test("TC-06: Once", arguments: [true, false])
        func once(allow: Bool) async throws {
            let curl = try await Program.curl()
            for _ in 1...2 {
                let request = try await curl.ask(server.url), alert = try await lulu.alert(for: request)
                if allow { try await alert.allow(lasts: .once) } else { try await alert.block(lasts: .once) }
                #expect(try await request.outcome() == (allow ? .passed : .refused))
            }
        }

        /// Never two wrong ones at once: LuLu lets nobody out of a field with a wrong number.
        @Test("TC-07: Expires in, without a time", arguments: [("", ""), ("abc", ""), ("", "-5"), ("0", "0")])
        func wrongTime(hours: String, minutes: String) async throws {
            let curl = try await Program.curl(), request = try await curl.ask(server.url)
            let alert = try await lulu.alert(for: request)
            try await alert.set(.process, .expires(hours: hours, minutes: minutes))
            try await alert.window.button("Allow").click()
            try await lulu.answer("ERROR: Enter a non-zero duration")
            #expect(try await request.outcome(within: 1) == nil)
            // Still open, so there is no rule.
            try await alert.block(lasts: .once)
            #expect(try await request.outcome() == .refused)
        }

        @Test("TC-07: Expires in, a number with letters after it")
        func almostTime() async throws {
            let curl = try await Program.curl(), request = try await curl.ask(server.url)
            let alert = try await lulu.alert(for: request)
            try await alert.set(.process, .expires(hours: "1abc", minutes: ""))
            try await alert.window.button("Allow").click()
            var refused = false
            do { try await lulu.answer("ERROR: Enter a non-zero duration", within: 5); refused = true } catch is VMTestError {}
            withKnownIssue("LuLu takes 1abc for one hour") { #expect(refused) }
            if refused { try await alert.block(lasts: .once) }
        }

        @Test("TC-08: Expires in one minute")
        func expires() async throws {
            let curl = try await Program.curl(), request = try await curl.ask(server.url)
            try await lulu.alert(for: request).allow(.endpoint, lasts: .expires(hours: "0", minutes: "1"))
            #expect(try await request.outcome() == .passed)
            #expect(try await curl.get(server.url) == .passed)
            // While the rule holds curl ends at once; without it an alert holds curl.
            let seconds = try await vm.sh("s=$(date +%s); while '\(curl.path)' -s -m 3 -o /dev/null \(server.url); do sleep 1; done; echo $(($(date +%s) - s))", timeout: 150)
            #expect(try #require(Int(seconds)) > 30)
            // The alert outlives the curl that raised it.
            try await lulu.app.window(id: "Alert").text(curl.name).expect(.exists)
            try await lulu.app.window(id: "Alert").text(curl.name).click()
            try await Alert(vm: vm, window: lulu.app.window(id: "Alert")).block(lasts: .once)
        }

        @Test("TC-09: Process lifetime")
        func processLifetime() async throws {
            let curl = try await Program.curl()
            let request = try await curl.ask(server.url + "1", server.url + "2", "http://\(server.address):\(Server.port)/3")
            try await lulu.alert(for: request).allow(lasts: .process)
            #expect(try await request.outcome() == .passed)
            let next = try await curl.ask(server.url)
            try await lulu.alert(for: next).block(lasts: .once)
            #expect(try await next.outcome() == .refused)
        }

        @Test("TC-47: Process + Kids")
        func kids() async throws {
            let bash = try await Program.copy(of: "/bin/bash"), curl = try await Program.curl()
            // The shell connects itself first, so that the question is about it.
            let request = try await bash.start("-c 'exec 3<>/dev/tcp/\(server.address)/\(Server.port) && exec 3>&- && \"\(curl.path)\" -sS -m 20 -o /dev/null \(server.url); exit $?'")
            try await lulu.alert(for: request).allow(.kids)
            #expect(try await request.outcome() == .passed)
            try await lulu.expectNoAlert()

            let alone = try await curl.ask(server.url)
            try await lulu.alert(for: alone).block(lasts: .once)
            #expect(try await alone.outcome() == .refused)
        }

        @Test("TC-49: UDP")
        func udp() async throws {
            let nc = try await Program.copy(of: "/usr/bin/nc"), arrived = Shared.file(randomName("udp"))
            try await vm.sh("""
            nohup /usr/bin/perl -MIO::Socket::INET -e '$s = IO::Socket::INET->new(LocalPort => 9999, Proto => "udp") or die; $| = 1; while (defined $s->recv($b, 99)) { print $b }' > \(arrived) 2>/dev/null &
            for i in $(seq 100); do lsof -nP -iUDP:9999 > /dev/null && exit 0; sleep 0.1; done; exit 1
            """)
            func send(_ text: String) async throws -> Request { try await nc.start("-u -w 5 \(server.address) 9999", input: text) }

            let first = try await send("one"), alert = try await lulu.alert(for: first)
            try await alert.showOptions()
            try await alert.window.text("9999 (UDP)").expect(.exists)
            try await alert.allow(lasts: .once)
            _ = try await first.code()
            #expect(try await vm.sh("cat \(arrived)") == "one")

            let second = try await send("two")
            try await lulu.alert(for: second).block()
            _ = try await second.code()
            _ = try await send("three").code()
            try await lulu.expectNoAlert()
            #expect(try await vm.sh("cat \(arrived)") == "one")
            try await vm.sh("pkill -f LocalPort")
        }

        @Test("TC-50: TCP of another program than curl")
        func tcp() async throws {
            let nc = try await Program.copy(of: "/usr/bin/nc"), arguments = "-z -w 20 \(server.address) \(Server.port)"
            let request = try await nc.start(arguments)
            try await lulu.alert(for: request).block()
            #expect(try await request.code() == 1)
            // Well before its 20 seconds are over.
            #expect(try await nc.start(arguments).code(within: 10) == 1)
            try await lulu.expectNoAlert()
        }

        @Test("TC-51: IPv6")
        func ipv6() async throws {
            let address = try await vm.sh("ifconfig en0 | awk '/inet6 fe80/ { print $2; exit }' | cut -d % -f 1"), url = "http://[\(address)%25en0]:\(Server.port)/"
            let curl = try await Program.curl(), request = try await curl.ask(url)
            let alert = try await lulu.alert(for: request)
            try await alert.target.expect(.value(containing: "fe80"))
            try await alert.block()
            #expect(try await request.outcome() == .refused)
            #expect(try await curl.get(url) == .refused)
            try await lulu.expectNoAlert()
        }

        /// With an old date of the file the bug comes every time; without it only when Spotlight is slow.
        @Test("TC-54: a program made after LuLu is not one that was there before")
        func newProgramWithOldDate() async throws {
            let curl = try await Program.curl()
            try await vm.sh("touch -t 202001010000 '\(curl.path)'")
            let request = try await curl.ask(server.url), outcome = try await request.outcome(within: 10)
            withKnownIssue("BUG-07: allowed without a question") { #expect(outcome == nil) }
            if outcome == nil { try await lulu.alert(for: request).block(lasts: .once) }
        }
    }
}
