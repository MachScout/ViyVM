import Testing
import ViyTest

extension Firewall {
    @Suite struct Menu {
        let vm = VM.current
        let lulu: LuLu, server: Server
        init() async throws { lulu = try await .ready(); server = try await .start() }

        private func blocked() async throws -> Program {
            let curl = try await Program.curl()
            try await lulu.rules { rules in try await rules.add(curl, .block) }
            #expect(try await curl.get(server.url) == .refused)
            return curl
        }

        @Test("TC-42: Quit ends the filter, and a new start brings it back")
        func quit() async throws {
            let curl = try await blocked()
            try await lulu.choose("Quit LuLu")
            try await lulu.dialog("until the next time you log in").button("Quit").click()
            try await lulu.app.expect(.gone)
            #expect(try await curl.becomes(.passed, server.url))
            try await lulu.restart()
            #expect(try await curl.becomes(.refused, server.url))
        }

        @Test("TC-44: Disable and Enable")
        func disable() async throws {
            let curl = try await blocked(), new = try await Program.curl()
            try await lulu.choose("Disable")
            #expect(try await curl.becomes(.passed, server.url))
            #expect(try await new.get(server.url) == .passed)
            try await lulu.expectNoAlert()
            try await lulu.choose("Enable")
            #expect(try await curl.becomes(.refused, server.url))
            let request = try await new.ask(server.url)
            try await lulu.alert(for: request).block(lasts: .once)
            #expect(try await request.outcome() == .refused)
        }

        @Test("TC-48: Network Monitor")
        func monitor() async throws {
            let bash = try await Program.copy(of: "/bin/bash")
            try await lulu.rules { rules in try await rules.add(bash, .allow) }
            // To outside: a connection of the machine with itself is not in its list.
            _ = try await bash.start("-c 'exec 3<>/dev/tcp/1.1.1.1/80; sleep 120'")
            try await lulu.choose("Network Monitor...")
            let monitor = vm.app("Netiquette")
            try await monitor.expect(.running, within: 30)
            try await monitor.element(where: { $0.text?.contains(bash.name) == true }).first.expect(.exists, within: 30)
            try await monitor.element(where: { $0.text?.contains(":80") == true }).first.expect(.exists)
            // macOS may ask whether it may look for devices, and that would lie over the windows of the next test.
            let question = vm.dialog(containing: "find devices on local networks")
            if (try? await question.expect(.exists, within: 5)) != nil { try await lulu.refuseLocalNetwork() }
            try await vm.sh("pkill -x \(bash.name)")
            try await monitor.kill()
        }

        @Test("TC-52: many connections")
        func many() async throws {
            let allowed = try await Program.curl(), blocked = try await blocked()
            try await lulu.rules { rules in try await rules.add(allowed, .allow) }
            func pids() async throws -> String { try await vm.sh("pgrep -x LuLu; pgrep -f lulu.extension.systemextension") }
            /// How many of them ended with this code.
            func count(_ program: Program, code: Int, of all: Int, together: Bool) async throws -> String {
                let one = "'\(program.path)' -s -m 20 -o /dev/null \(server.url); echo $?"
                return try await vm.sh("{ for i in $(seq \(all)); do \(together ? "(\(one)) &" : "\(one);") done; wait; } | grep -cx \(code)", timeout: 120)
            }
            let before = try await pids()
            #expect(try await count(allowed, code: 0, of: 100, together: false) == "100")
            #expect(try await count(blocked, code: 7, of: 100, together: false) == "100")
            #expect(try await count(blocked, code: 7, of: 40, together: true) == "40")
            try await lulu.expectNoAlert()
            #expect(try await pids() == before)
        }
    }
}

/// On a machine of its own, for nothing is left afterwards.
@Suite(.needsLuLu, .vm(LuLuApp.ready)) struct Uninstall {
    @Test("TC-53: Uninstall")
    func uninstall() async throws {
        let vm = VM.current, lulu = try await LuLu.ready(), server = try await Server.start(), curl = try await Program.curl()
        try await lulu.rules { rules in try await rules.add(curl, .block) }
        #expect(try await curl.get(server.url) == .refused)
        try await lulu.choose("Uninstall LuLu")
        try await lulu.dialog("Uninstall LuLu?").button("Uninstall").click()
        try await vm.app(id: "com.apple.SecurityAgent").element(.secureTextField).typeCredential("macos", .password, submit: true, within: 30)
        try await lulu.app.expect(.gone, within: 60)

        #expect(try await curl.becomes(.passed, server.url, within: 60))
        #expect(try await vm.run("ls -d /Applications/LuLu.app /Library/Objective-See/LuLu").output == "")
        // macOS takes the extension away for good only at the next start.
        let extensions = try await vm.sh("systemextensionsctl list")
        #expect(!extensions.contains("[activated enabled]"), "\(extensions)")
    }
}
