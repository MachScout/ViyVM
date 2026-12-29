import Testing
import ViyTest

extension Firewall {
    /// Each puts back what it changed; when one fails, the next gets a new machine.
    @Suite struct Settings {
        let vm = VM.current
        let lulu: LuLu, server: Server
        init() async throws { lulu = try await .ready(); server = try await .start() }

        /// A program that has a rule already.
        private func curl(_ action: RulesWindow.Action) async throws -> Program {
            let curl = try await Program.curl()
            try await lulu.rules { rules in try await rules.add(curl, action) }
            return curl
        }

        @Test("TC-25: DNS and the machine itself")
        func dnsAndLocalhost() async throws {
            let nc = try await Program.copy(of: "/usr/bin/nc"), curl = try await Program.curl()
            func ask() async throws -> Request { try await nc.start("-u -w 3 1.1.1.1 53", input: "hi") }
            #expect(try await ask().code() == 0)
            #expect(try await curl.get(server.local) == .passed)
            try await lulu.expectNoAlert()

            try await lulu.settings("Rules") { it in
                try await it.set("Allow DNS Traffic", false)
                try await it.set("Allow Localhost Traffic", false)
            }
            try await lulu.alert(for: try await ask()).block(lasts: .once)
            let request = try await curl.ask(server.local)
            try await lulu.alert(for: request).block(lasts: .once)
            #expect(try await request.outcome() == .refused)

            try await lulu.settings("Rules") { it in
                try await it.set("Allow DNS Traffic", true)
                try await it.set("Allow Localhost Traffic", true)
            }
            #expect(try await curl.get(server.local) == .passed)
            try await lulu.expectNoAlert()
        }

        @Test("TC-27: Passive Mode that allows and makes no rules")
        func passiveAllows() async throws {
            let blocked = try await curl(.block), new = try await Program.curl()
            try await lulu.settings("Mode") { mode in try await mode.passiveMode(connections: "Allowed", rules: "No") }
            #expect(try await new.get(server.url) == .passed)
            #expect(try await blocked.get(server.url) == .refused)
            try await lulu.expectNoAlert()
            try await lulu.settings("Mode") { mode in try await mode.set("Passive Mode", false) }
            try await lulu.rules { rules in try await rules.find(new, rules: 0) }
        }

        @Test("TC-28: Passive Mode that blocks and makes rules")
        func passiveBlocks() async throws {
            let allowed = try await curl(.allow), new = try await Program.curl()
            try await lulu.settings("Mode") { mode in try await mode.passiveMode(connections: "Blocked", rules: "Yes") }
            #expect(try await new.get(server.url) == .refused)
            #expect(try await allowed.get(server.url) == .passed)
            try await lulu.expectNoAlert()
            try await lulu.settings("Mode") { mode in try await mode.set("Passive Mode", false) }
            try await lulu.rules { rules in
                try await rules.find(new, rules: 1)
                try await rules.rows[1].text(containing: "Block").expect(.exists)
            }
        }

        @Test("TC-29: Block Mode")
        func blockMode() async throws {
            let allowed = try await curl(.allow)
            #expect(try await allowed.get(server.url) == .passed)
            try await lulu.settings("Mode") { mode in try await mode.blockMode(true) }
            #expect(try await allowed.get(server.url) == .refused)
            #expect(try await allowed.get(server.local) == .refused)
            #expect(try await Program("/usr/bin/curl").get(server.url) == .refused)
            try await lulu.settings("Mode") { mode in try await mode.blockMode(false) }
            #expect(try await allowed.get(server.url) == .passed)
        }

        @Test("TC-30: the Allow List in Block Mode")
        func allowList() async throws {
            let allowed = try await curl(.allow), new = try await Program.curl(), list = Shared.file(randomName("allow"))
            try await vm.write("example.com\n", to: list)
            try await lulu.settings("Lists") { it in
                try await it.use(.allow, list)
                try await it.show("Mode")
                try await it.blockMode(true)
            }
            #expect(try await allowed.becomes(.passed, "https://example.com"))
            #expect(try await new.get("https://example.com") == .passed)
            #expect(try await allowed.get(server.url) == .refused)
            try await lulu.settings("Mode") { it in
                try await it.blockMode(false)
                try await it.show("Lists")
                try await it.set("Allow List:", false)
            }
        }

        @Test("TC-31, 32: the Block List, and a change of its file")
        func blockList() async throws {
            let allowed = try await curl(.allow), list = Shared.file(randomName("block"))
            try await vm.write("example.org\n1.0.0.1\n", to: list)
            try await lulu.settings("Lists") { it in try await it.use(.block, list) }
            #expect(try await allowed.becomes(.refused, "http://1.0.0.1"))
            #expect(try await Program("/usr/bin/curl").get("http://1.0.0.1") == .refused)
            // The name is blocked where it is looked up, or where it is connected to.
            #expect(try await allowed.get("https://example.org") != .passed)
            #expect(try await allowed.get("https://example.com") == .passed)
            #expect(try await allowed.get(server.url) == .passed)

            try await vm.sh("printf '\(server.address)\\n' >> \(list)")
            #expect(try await allowed.becomes(.refused, server.url, within: 60))
            try await lulu.settings("Lists") { it in try await it.set("Block List:", false) }
            #expect(try await allowed.becomes(.passed, server.url))
        }

        @Test("TC-33: a list that is not there")
        func missingList() async throws {
            let missing = Shared.file(randomName("missing"))
            try await lulu.settings("Lists") { it in
                try await it.use(.block, missing)
                var told = false
                do { try await lulu.dialog("ERROR").button("OK").click(within: 5); told = true } catch is VMTestError {}
                withKnownIssue("BUG-06: the path is taken without a word") { #expect(told) }
                try await it.set("Block List:", false)
            }
        }

        @Test("TC-38: Check Now")
        func update() async throws {
            try await lulu.settings("Update") { it in
                try await it.window.button("Check Now").click()
                // "Installed version (4.6.0), is the latest." until the next one is out, then "a new version (…) is available!".
                try await it.window.text(containing: "version (").first.expect(.exists, within: 30)
            }
        }

        @Test("TC-39: No Icon Mode")
        func noIcon() async throws {
            let curl = try await Program.curl()
            // Without the icon there is no menu, so the window stays open.
            try await lulu.settings("Mode") { mode in
                try await mode.set("No Icon Mode", true)
                try await lulu.icon.expect(.gone)
                let request = try await curl.ask(server.url)
                try await lulu.alert(for: request).block()
                #expect(try await request.outcome() == .refused)
                try await mode.set("No Icon Mode", false)
                try await lulu.icon.expect(.exists)
            }
        }

        @Test("TC-40: No VirusTotal Mode")
        func noVirusTotal() async throws {
            let curl = try await Program.curl()
            try await lulu.settings("Mode") { mode in try await mode.set("No VirusTotal Mode", true) }
            let alert = try await lulu.alert(for: try await curl.ask(server.url))
            try await alert.virusTotal.expect(.disabled)
            try await alert.block(lasts: .once)
            try await lulu.settings("Mode") { mode in try await mode.set("No VirusTotal Mode", false) }
        }

        @Test("TC-56: the texts of Mode")
        func texts() async throws {
            try await lulu.settings("Mode") { mode in
                let text = try await mode.window.text(containing: "New connections should").first.info().text
                withKnownIssue("BUG-08: be be") { #expect(text == "New connections should be:") }
            }
        }
    }

    @Suite struct Profiles {
        let vm = VM.current
        let lulu: LuLu, server: Server
        /// LuLu reads the date of its installation once, at the first connection of a program that is not from Apple and has no rule. In a new profile
        /// there is no date, and until its extension starts anew LuLu would ask about programs that were there before it, itself too. So first one in Default.
        init() async throws {
            lulu = try await .ready(); server = try await .start()
            try await lulu.refuse(try await Program.curl().ask(server.url))
        }
        private func folders() async throws -> String { try await vm.sh("ls /Library/Objective-See/LuLu/Profiles") }

        @Test("TC-34, 36: names, a new profile, and deleting it")
        func addAndDelete() async throws {
            let name = randomName("p")
            try await lulu.settings("Profiles") { it in
                try await it.window.button("Add Profile").click()
                let sheet = it.window.window()
                try await sheet.button("Next").click()
                try await lulu.answer("Profile name can't be blank")
                try await sheet.textField().type("Default")
                try await sheet.button("Next").click()
                try await lulu.answer("'Default' is a reserved profile name.")
                try await sheet.button("Cancel").click()
                try await sheet.expect(.gone)

                try await it.addProfile(name)
                #expect(try await folders() == name)
                // The one in use: LuLu goes back to Default.
                try await it.deleteProfile(name)
                try await it.expectProfile("Default")
                #expect(try await folders() == "")

                // One that is not in use.
                try await it.addProfile(name)
                try await it.profiles[0].radioButton().click()
                try await lulu.answer("Current profile is now: 'Default'.")
                try await it.deleteProfile(name)
                try await it.expectProfile("Default")
                #expect(try await folders() == "")
            }
        }

        @Test("TC-35: every profile has its own rules")
        func switching() async throws {
            let curl = try await Program.curl(), name = randomName("p")
            try await lulu.rules { rules in try await rules.add(curl, .block) }
            try await lulu.settings("Profiles") { it in try await it.addProfile(name) }
            let request = try await curl.ask(server.url)
            try await lulu.alert(for: request).allow()
            #expect(try await request.outcome() == .passed)

            try await lulu.settings("Profiles") { it in
                try await it.profiles[0].radioButton().click()
                try await lulu.answer("Current profile is now: 'Default'.")
            }
            #expect(try await curl.get(server.url) == .refused)

            try await lulu.choose("Profiles", "Switch", name)
            try await lulu.answer("Current profile is now: '\(name)'.")
            #expect(try await curl.get(server.url) == .passed)
            try await lulu.settings("Profiles") { it in try await it.deleteProfile(name) }
        }
    }
}

/// On a machine of its own: without the permission for Apple the services of macOS ask too, at any time and over other windows.
@Suite(.needsLuLu, .vm(LuLuApp.ready)) struct ApplePrograms {
    /// Not `curl` or `nc`: LuLu always asks about those of Apple, for anybody can use them.
    @Test("TC-26: programs of Apple")
    func apple() async throws {
        let vm = VM.current, lulu = try await LuLu.ready()
        #expect(try await Program("/usr/bin/dig").start("+tcp +tries=1 +time=20 @1.1.1.1 example.org").code() == 0)
        try await lulu.expectNoAlert()

        try await lulu.choose("Settings...")
        let settings = SettingsWindow(lulu: lulu, window: lulu.app.window(containing: "Settings"))
        try await settings.show("Rules")
        try await settings.set("Allow Apple Programs", false)
        // Another program: the first has a rule by now.
        let host = Program("/usr/bin/host"), request = try await host.start("-T -W 20 -R 1 example.org 1.1.1.1")
        let alert = vm.dialog(containing: host.path)
        // Pressed and not clicked, for another alert may lie over it.
        try await alert.button("Block").press(within: 20)
        try await alert.expect(.gone)
        #expect(try #require(await request.code()) != 0)
    }
}

/// On a machine of its own: with the protection on nothing ends LuLu between two tests.
@Suite(.needsLuLu, .vm(LuLuApp.ready)) struct SelfDefense {
    /// Only the application and only against the user of the VM. Its extension belongs to root, so a refusal there would prove nothing.
    @Test("TC-37: nobody ends or stops LuLu", .macOS(27...))
    func protects() async throws {
        let vm = VM.current, lulu = try await LuLu.ready()
        func signal(_ name: String) async throws -> Ran { try await vm.run("kill -\(name) $(pgrep -x LuLu)") }
        #expect(try await signal("STOP").status == 0)
        #expect(try await signal("CONT").status == 0)

        try await lulu.choose("Settings...")
        let window = lulu.app.window(containing: "Settings"), waiting = window.text(containing: "waiting for Full Disk Access")
        try await window.button("Security").click()
        try await window.checkBox("Self-Defense").click()
        try await lulu.answer("Full Disk Access Required")
        try await waiting.expect(.exists)
        try await vm.grant(.fullDiskAccess, to: LuLuApp.id)
        try await waiting.expect(.gone, within: 60)
        try await window.checkBox("Self-Defense").expect(.value(1))

        for name in ["STOP", "TERM", "KILL"] {
            let ran = try await signal(name)
            #expect(ran.status != 0 && ran.errors.contains("not permitted"), "\(name): \(ran.errors)")
        }
        #expect(try await lulu.runs())
    }
}
