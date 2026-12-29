import Foundation
import Testing
import ViyTest

extension Firewall {
    @Suite struct Rules {
        let vm = VM.current
        let lulu: LuLu, server: Server
        init() async throws { lulu = try await .ready(); server = try await .start() }

        @Test("TC-10: the views of the rules")
        func views() async throws {
            let curl = try await Program.curl()
            try await lulu.rules { rules in
                try await rules.add(curl, .block)
                try await rules.show("Default Rules", title: "Operating System Programs (required for system functionality)")
                try await rules.rows.first.expect(.exists)
                try await rules.show("All Rules", title: "All Rules")
                try await rules.find(curl, rules: 1)
                for (view, title, count) in [
                    ("User-created Rules", "User-specified Programs (manually added, or in response to an alert)", 1),
                    ("Recent Rules", "Added in last 24 hours (sorted by creation time)", 1),
                    ("Default Rules", "Operating System Programs (required for system functionality)", 0),
                    ("Apple Rules", "Apple Programs (automatically allowed & added here if 'allow apple programs' is set)", 0),
                    ("3rd-party Rules", "Pre-installed 3rd-party Programs (automatically allowed & added here if 'allow installed applications' is set)", 0),
                    ("Passively-created Rules", "Added passively (either if 'passive mode' is set, or no user was logged in when rule was created)", 0),
                ] {
                    try await rules.show(view, title: title)
                    try await rules.expectRows(count == 0 ? 0 : count + 1)
                }
                try await rules.show("All Rules", title: "All Rules")
            }
        }

        @Test("TC-11: search")
        func search() async throws {
            let curl = try await Program.curl()
            try await lulu.rules { rules in
                try await rules.add(curl, .block, address: "192.0.2.77")
                try await rules.search.type(curl.name.uppercased())
                try await rules.expectRows(2)
                try await rules.search.type("192.0.2.77")
                try await rules.expectRows(2)
                try await rules.rows[0].text(curl.name).expect(.exists)
                try await rules.search.type("zzz[(*")
                try await rules.expectRows(0)
                try await rules.search.type("")
                try await rules.rows[4].expect(.exists)
            }
        }

        @Test("TC-12, 13, 14: a new rule with a wrong path, port or expression")
        func wrongInput() async throws {
            let curl = try await Program.curl()
            try await lulu.rules { rules in
                let form = try await rules.newRule()
                try await form.fill(path: "/nonexistent/zzz")
                var said = try await form.refusal(lulu)
                #expect(said.contains("ERROR: invalid path") && said.contains("/nonexistent/zzz does not exist!"))
                for port in ["99999", "443abc", "0"] {
                    try await form.fill(path: curl.path, port: port)
                    said = try await form.refusal(lulu)
                    #expect(said.contains("ERROR: invalid port") && said.contains("\(port) is not a valid port number (1-65535)"))
                }
                try await form.fill(path: curl.path, address: "([a-z", port: "443", regex: true)
                said = try await form.refusal(lulu)
                #expect(said.contains("ERROR: invalid regex"))
                try await form.cancel()
                try await rules.find(curl, rules: 0)
            }
        }

        /// The names are the point here, so it needs the internet.
        @Test("TC-15: Allow for a name and a port is stronger than Block for the program")
        func precedence() async throws {
            let curl = try await Program.curl()
            try await lulu.rules { rules in try await rules.add(curl, .allow, address: "example.com", port: "443") }
            #expect(try await curl.get("https://example.com") == .passed)
            let request = try await curl.ask(server.url)
            try await lulu.alert(for: request).block()
            #expect(try await request.outcome() == .refused)
            #expect(try await curl.get("https://example.com") == .passed)
            #expect(try await curl.get("http://example.com") == .refused)
            #expect(try await curl.get(server.url) == .refused)
            try await lulu.expectNoAlert()
        }

        @Test("TC-16: a rule switched off and on")
        func disable() async throws {
            let curl = try await Program.curl()
            try await lulu.rules { rules in
                try await rules.add(curl, .block)
                try await rules.find(curl, rules: 1)
                try await rules.choose("Disable Rule", row: 1)
            }
            let request = try await curl.ask(server.url)
            try await lulu.alert(for: request).allow(lasts: .once)
            #expect(try await request.outcome() == .passed)
            try await lulu.rules { rules in
                try await rules.find(curl, rules: 1)
                try await rules.choose("Enable Rule", row: 1)
            }
            #expect(try await curl.get(server.url) == .refused)
            try await lulu.expectNoAlert()
        }

        @Test("TC-17: a rule changed to a regular expression")
        func edit() async throws {
            let curl = try await Program.curl()
            try await lulu.rules { rules in
                try await rules.add(curl, .block)
                try await rules.find(curl, rules: 1)
                let form = try await rules.edit(row: 1)
                try await form.fill(path: curl.path, address: #"^example\.(com|org)$"#, regex: true, .allow)
                try await form.submit()
                try await form.window.expect(.gone)
                try await rules.find(curl, rules: 1)
                try await rules.rows[1].text(containing: "Allow").expect(.exists)
            }
            #expect(try await curl.get("https://example.com") == .passed)
            #expect(try await curl.get("https://example.org") == .passed)
            try await lulu.refuse(try await curl.ask("https://www.example.com"))
            try await lulu.refuse(try await curl.ask(server.url))
        }

        @Test("TC-18: a deleted rule")
        func delete() async throws {
            let curl = try await Program.curl()
            try await lulu.rules { rules in
                try await rules.add(curl, .block)
                try await rules.find(curl, rules: 1)
                try await rules.choose("Delete Rule", row: 1)
                try await rules.expectRows(0)
            }
            let request = try await curl.ask(server.url)
            try await lulu.alert(for: request).block(lasts: .once)
            #expect(try await request.outcome() == .refused)
        }

        @Test("TC-19: a rule for a folder")
        func folder() async throws {
            let folder = randomName("folder"), path = "\(Program.folder)/\(folder)"
            let programs = [try await Program.curl(in: path), try await Program.curl(in: path), try await Program.curl(in: "\(path)/sub")]
            try await lulu.rules { rules in
                try await rules.add(Program("\(path)/*"), .block)
                try await rules.search.type(folder)
                try await rules.rows[0].text("Programs within \"\(folder)/\"").expect(.exists)
            }
            for program in programs { #expect(try await program.get(server.url) == .refused) }
            try await lulu.expectNoAlert()
        }

        @Test("TC-20: capital letters in a name")
        func capitals() async throws {
            let curl = try await Program.curl()
            try await lulu.rules { rules in try await rules.add(curl, .block, address: "Example.COM") }
            #expect(try await curl.get("https://example.com") == .refused)
            try await lulu.expectNoAlert()
        }

        @Test("TC-21: a URL in place of a host")
        func url() async throws {
            let curl = try await Program.curl()
            try await lulu.rules { rules in
                let form = try await rules.newRule()
                try await form.fill(path: curl.path, address: "https://example.com/")
                let said = try await form.refusal(lulu)
                withKnownIssue("BUG-03: it speaks of a CIDR, not of a host") { #expect(!said.contains("CIDR")) }
                try await form.cancel()
            }
        }

        @Test("TC-22: export of the user's rules, and their import")
        func exportAndImport() async throws {
            let curl = try await Program.curl(), folder = randomName("export"), file = Shared.file("\(folder)/rules.json")
            try await vm.sh("mkdir -p \(Shared.file(folder))")
            try await lulu.rules { rules in try await rules.add(curl, .block) }
            try await lulu.choose("Rules", "Export...")
            let panel = lulu.app.window(id: "save-panel"), box = panel.checkBox("Only export user created rules")
            if try await box.info().isOn == false { try await box.click() }
            try await panel.element(id: "saveAsNameTextField").expect(.value(containing: "rules"))
            try await vm.chooseFile(file)
            try await vm.app(id: "com.apple.finder").window(folder).expect(.exists, within: 20)

            struct Rule: Decodable { var path: String, type: Int }
            let rules = try JSONDecoder().decode([String: [Rule]].self, from: Data(try await vm.sh("cat \(file)").utf8)).values.flatMap { $0 }
            #expect(rules.contains { $0.path.hasSuffix(curl.name) })
            #expect(rules.allSatisfy { $0.type == 3 }, "3 are the rules of the user")

            try await lulu.rules { rules in
                try await rules.find(curl, rules: 1)
                try await rules.choose("Delete Rule", row: 1)
                try await rules.expectRows(0)
            }
            try await importRules(file)
            try await lulu.answer("Imported \(rules.count) rules")
            try await closeRules()
            #expect(try await curl.get(server.url) == .refused)
        }

        @Test("TC-23: Cleanup removes the rules of programs that are gone")
        func cleanup() async throws {
            let gone = try await Program.curl(), stays = try await Program.curl()
            try await lulu.rules { rules in try await rules.add(gone, .block); try await rules.add(stays, .block) }
            try await vm.sh("rm '\(gone.path)'")
            try await lulu.choose("Rules", "Cleanup")
            try await lulu.answer("Clean up rules referencing deleted, expired, or terminated items?")
            try await lulu.answer("Cleaned up ")
            try await lulu.rules { rules in
                try await rules.find(gone, rules: 0)
                try await rules.find(stays, rules: 1)
            }
        }

        @Test("TC-24: import of something else than rules", arguments: ["not json {{{", #"{"x":1}"#])
        func importNonsense(contents: String) async throws {
            let curl = try await Program.curl(), file = Shared.file(randomName("bad") + ".json")
            try await vm.write(contents, to: file)
            try await lulu.rules { rules in try await rules.add(curl, .block) }
            try await importRules(file)
            try await lulu.answer("ERROR: Failed to import rules")
            #expect(try await curl.get(server.url) == .refused)
        }

        /// It loses every rule of the user; other tests make their own.
        @Test("TC-24: import of a file without a usable rule")
        func importWithoutRules() async throws {
            let curl = try await Program.curl(), file = Shared.file(randomName("odd") + ".json")
            try await vm.write(#"{"/tmp/q":[{"path":"/tmp/q","action":"zzz"}]}"#, to: file)
            try await lulu.rules { rules in try await rules.add(curl, .block) }
            try await importRules(file)
            // "Imported 0 rules" with the bug, an error without it.
            try await lulu.dialog("mport").button("OK").click()
            try await closeRules()
            try await lulu.rules { rules in
                try await rules.search.type(curl.name)
                // Until the search has taken the rules of the others away.
                try await rules.rows[2].expect(.gone)
                let kept = try await rules.rows.all().count == 2
                withKnownIssue("BUG-05: the rules of the user are gone") { #expect(kept) }
            }
        }

        @Test("TC-41: rules made in Passive Mode")
        func passive() async throws {
            let curl = try await Program.curl()
            try await lulu.settings("Mode") { mode in try await mode.passiveMode(connections: "Blocked", rules: "Yes") }
            #expect(try await curl.get(server.url) == .refused)
            try await lulu.settings("Mode") { mode in try await mode.set("Passive Mode", false) }
            try await lulu.rules { rules in
                try await rules.show("Passively-created Rules", title: "Added passively (either if 'passive mode' is set, or no user was logged in when rule was created)")
                try await rules.find(curl, rules: 1)
                try await rules.show("Apple Rules", title: "Apple Programs (automatically allowed & added here if 'allow apple programs' is set)")
                try await rules.expectRows(0)
                try await rules.show("All Rules", title: "All Rules")
            }
        }

        @Test("TC-45: a program chosen in a panel, and its paths")
        func browse() async throws {
            let calculator = Program("/System/Applications/Calculator.app")
            try await lulu.rules { rules in
                let form = try await rules.newRule()
                try await form.window.button("Browse").click()
                try await vm.chooseFile(calculator.path)
                try await form.window.textField()[0].expect(.value(ElementValue(calculator.path)))
                try await form.submit()
                try await form.window.expect(.gone)

                try await rules.search.type("Calculator")
                try await rules.expectRows(2)
                try await rules.rows[1].text(containing: "Block").expect(.exists)
                try await rules.choose("Display Path(s)", row: 0)
                let paths = rules.window.window()
                try await paths.element(where: { $0.text?.contains("\(calculator.path)/Contents/MacOS/Calculator") == true }).expect(.exists)
                try await paths.button("Close").click()
                try await paths.expect(.gone)
                try await rules.choose("Delete Rule", row: 1)
                try await rules.expectRows(0)
            }
        }

        @Test("TC-46: all rules of a program at once")
        func deleteAll() async throws {
            let curl = try await Program.curl()
            try await lulu.rules { rules in
                try await rules.add(curl, .allow, address: server.address)
                try await rules.add(curl, .block, address: "1.1.1.1")
                try await rules.find(curl, rules: 2)
                try await rules.choose("Delete Rules", row: 0)
                try await rules.expectRows(0)
            }
            let request = try await curl.ask(server.url)
            try await lulu.alert(for: request).block(lasts: .once)
            #expect(try await request.outcome() == .refused)
        }

        // MARK: Files

        private func importRules(_ file: String) async throws {
            try await lulu.choose("Rules", "Import...")
            try await vm.chooseFile(file)
        }

        /// The menu opens the rules under its panels, and they stay.
        private func closeRules() async throws {
            let window = lulu.app.window(id: "Rules")
            try await window.expect(.exists)
            try await lulu.app.expect(.active)
            try await vm.keys("cmd+w")
            try await window.expect(.gone)
        }
    }
}
