import Foundation
import SQLite3
import Testing
@testable import ViyGuestCore
import ViyProtocol

/// Real outputs are of macOS 27.4, shortened and with other names. Those that need root are assumed, and say so.
@Suite struct SystemReadersTests {
    @Test func theDomainOfLaunchdIsRead() {
        let text = "system = {\n\ttype = system\n\tservice count = 4\n\tservices = {\n\t\t    2056      - \tcom.apple.diskimagesiod.151B86E5\n\t\t       0   (pe) \tcom.example.daemon\n\t\t    2679      - \tNetworkExtension.com.example.ext.6.0.1 .261\n\t\t       0      0 \torg.example.tool\n\t}\n\n\tunmanaged processes = {\n\t\t1 = {\n\t\t\tx\tnot.a.service\n\t\t}\n\t}\n\tdisabled services = {\n\t\t\"com.example.daemon\" => disabled\n\t\t\"org.example.tool\" => enabled\n\t\t\"org.example.old\" => true\n\t}\n\tproperties = uncorked\n}\n"
        let d = LaunchServices.domainState(text)
        #expect(d.labels == ["com.apple.diskimagesiod.151B86E5", "com.example.daemon", "NetworkExtension.com.example.ext.6.0.1 .261", "org.example.tool"] && d.disabled == ["com.example.daemon", "org.example.old"])
        #expect(d.labels.filter { !LaunchServices.leaveOut($0) } == ["com.example.daemon", "org.example.tool"])
    }

    @Test func aServiceOfLaunchdIsRead() {
        let own = "system/com.example.daemon = {\n\tactive count = 2\n\tpath = /Library/LaunchDaemons/com.example.daemon.plist\n\ttype = LaunchDaemon\n\tstate = running\n\n\tprogram = /Library/Example/daemon\n\targuments = {\n\t\t/Library/Example/daemon\n\t\t-v\n\t}\n\n\tdefault environment = {\n\t\tPATH => /usr/bin:/bin\n\t}\n\n\tusername = _example\n\tdomain = system\n\tproperties = partial import | runatload | inferred program | managed LWCR\n}\n"
        #expect(LaunchServices.service(own) == ["from": "/Library/LaunchDaemons/com.example.daemon.plist", "starts": "/Library/Example/daemon -v", "as": "_example", "runs": "at load"])
        // Brought by an application: the number of the process of smd may not be told, it changes.
        let brought = "gui/501/com.example.helper = {\n\tpath = (submitted by smd.614)\n\ttype = Submitted\n\tmanaged_by = com.apple.xpc.ServiceManagement\n\tstate = running\n\n\tprogram identifier = Contents/Resources/Helper (mode: 2)\n\tparent bundle identifier = com.example.app\n\tproperties = partial import | keepalive | runatload | resolve program\n}\n"
        #expect(LaunchServices.service(brought) == ["starts": "Contents/Resources/Helper", "of": "com.example.app", "runs": "always"])
    }

    @Test func servicesComeFromFilesAndFromLaunchd() throws {
        func plist(_ p: [String: Any]) -> Data { try! PropertyListSerialization.data(fromPropertyList: p, format: .xml, options: 0) }
        let folder = "/Library/LaunchDaemons"
        let files = [folder + "/a.plist": plist(["Label": "com.example.a", "ProgramArguments": ["/x/a", "-d"], "KeepAlive": true]), folder + "/b.plist": plist(["Label": "com.example.b", "Program": "/x/b", "UserName": "_b", "KeepAlive": ["SuccessfulExit": false]]), folder + "/c.plist": Data("no".utf8)]
        var s = SystemSource { w, _ in
            let out = switch w.last! {
            case "system": "system = {\n\tservices = {\n\t\t 1 - \tcom.example.a\n\t\t 1 - \tcom.apple.x\n\t\t 1 - \tcom.vix.cron\n\t\t 1 - \tTEAM.com.example.ext\n\t}\n\tdisabled services = {\n\t\t\"com.example.b\" => disabled\n\t}\n}\n"
            case "system/com.vix.cron": "system/com.vix.cron = {\n\tpath = /System/Library/LaunchDaemons/com.vix.cron.plist\n\tprogram = /usr/sbin/cron\n}\n"
            case "system/TEAM.com.example.ext": "x = {\n\tpath = (submitted by smd[614])\n\tprogram = /Library/SystemExtensions/E389/x.systemextension/Contents/MacOS/x\n}\n"
            default: "x = {\n\tpath = \(folder)/a.plist\n\tprogram = /x/a\n\tproperties = keepalive\n}\n"
            }
            return ExecResult(status: 0, output: out, errors: "")
        }
        s.file = { files[$0] }; s.list = { $0 == folder ? files.keys.map { ($0 as NSString).lastPathComponent }.sorted() : [] }
        let all = try LaunchServices.daemons(s)
        #expect(all.map(\.id) == ["c.plist", "com.example.a", "com.example.b"])
        #expect(all[1].facts == ["as": "root", "starts": "/x/a -d", "runs": "always", "from": folder + "/a.plist", "loaded": "yes"])
        #expect(all[2].facts == ["as": "_b", "starts": "/x/b", "runs": "always", "from": folder + "/b.plist", "loaded": "no", "disabled": "yes"])
        #expect(throws: Unreadable.self) { try LaunchServices.agents(s) }
    }

    /// Assumed: the command needs root. Its form is that of macOS 13 to 15 as people show it in public reports.
    @Test func backgroundItemsAreRead() {
        let text = """
        ========================
         Records for UID -2 : FFFFEEEE-DDDD-CCCC-BBBB-AAAAFFFFFFFE
        ========================

         ServiceManagement migrated: true
         LaunchServices registered: true

         Items:

         #1:
                         UUID: 11111111-2222-3333-4444-555555555555
                         Name: Example Inc
               Developer Name: (null)
                         Type: developer (0x20)
                  Disposition: [disabled, allowed, not notified] (0x2)
                   Identifier: Example Inc
                          URL: (null)
                   Generation: 0
          Embedded Item Identifiers:
            #1: 16.com.example.daemon

         #2:
                         UUID: 11111111-2222-3333-4444-555555555556
                         Name: exampled
               Developer Name: Example Inc
              Team Identifier: ABCDE12345
                         Type: legacy daemon (0x10010)
                        Flags: [ legacy ] (0x1)
                  Disposition: [enabled, allowed, notified] (0xb)
                   Identifier: 16.com.example.daemon
                          URL: file:///Library/LaunchDaemons/com.example.daemon.plist
              Executable Path: /Library/Example/exampled
                   Generation: 3
            Parent Identifier: Example Inc

         #3:
                         Name: gone
                         Type: legacy agent (0x10008)
                  Disposition: [enabled, allowed, notified] (0xb)
                   Identifier: 8.com.example.gone
                          URL: file:///Library/LaunchAgents/com.example.gone.plist

         #4:
                         Name: Example
                         Type: app (0x2)
                  Disposition: [disabled, allowed, not notified] (0x2)
                   Identifier: 2.com.example.app
                          URL: file:///Applications/Example.app/
          Embedded Item Identifiers:
            #1: 16.com.example.daemon

         #5:
                         Name: Opens
                         Type: app (0x2)
                  Disposition: [enabled, allowed, notified] (0xb)
                   Identifier: 2.com.example.opens
                          URL: file:///Applications/Opens.app/

        ========================
         Records for UID 501 : 22222222-DDDD-CCCC-BBBB-AAAAFFFFFFFE
        ========================

         Items:

         #1:
                         Name: Example Helper
                         Type: login item (0x4)
                  Disposition: [enabled, disallowed, notified] (0x9)
                   Identifier: 4.com.example.helper
                          URL: Contents/Library/LoginItems/Helper.app
        """
        let all = BackgroundItems.parse(text) { !$0.contains("gone") }
        // An application that only stands over its services is no item itself; one that opens at login is.
        #expect(all.map(\.id) == ["com.example.daemon", "com.example.helper (user 501)", "com.example.opens"])
        #expect(all[0].facts == ["type": "legacy daemon", "name": "exampled", "developer": "Example Inc", "team": "ABCDE12345", "from": "/Library/LaunchDaemons/com.example.daemon.plist", "starts": "/Library/Example/exampled", "enabled": "yes", "allowed": "yes"])
        #expect(all[1].facts["allowed"] == "no" && all[1].facts["enabled"] == "yes")
    }

    @Test func extensionsAreRead() {
        let all = SystemLists.systemExtensions("""
        3 extension(s)
        --- com.apple.system_extension.network_extension (Go to 'System Settings > General > Login Items & Extensions > Network Extensions' to modify these system extension(s))
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        \t\tABCDE12345\tcom.example.ext (3.0/182)\tExample\t[terminated waiting to uninstall on reboot]
        *\t*\tABCDE12345\tcom.example.ext (3.0/183)\tExample\t[activated enabled]
        --- com.apple.system_extension.endpoint_security (Go to 'System Settings')
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        *\t*\tABCDE12345\tcom.example.ext (3.0/183)\tExample\t[activated enabled]
        """)
        #expect(all.map(\.id) == ["com.example.ext", "com.example.ext (3.0/183, endpoint_security)", "com.example.ext (3.0/182)"])
        #expect(all[0].facts == ["kind": "network_extension", "name": "Example", "team": "ABCDE12345", "version": "3.0/183", "state": "activated enabled"])
        #expect(SystemLists.systemExtensions("0 extension(s)\n").isEmpty)
        // Those of others stand in the same table.
        #expect(SystemLists.kernelExtensions("Index Refs Address            Size       Wired      Name (Version) UUID <Linked Against>\n    3  216 0                  0          0          com.apple.kpi.bsd (27.4.0) 61741A75-F962-34B8-8994-19057CC39B4A <>\n  262    0 0xfffffe0007873b30 0x7898     0x7898     com.example.driver (5.0.1) 6EEE64C4-B574-3D85-AE95-AAD9D84B7153 <246 199>\n") == [SystemItem("com.example.driver", ["version": "5.0.1"])])
    }

    @Test func packagesAreReadFromTheirReceipts() throws {
        @Sendable func receipt(_ id: String) -> Data { try! PropertyListSerialization.data(fromPropertyList: ["PackageIdentifier": id, "PackageVersion": "1.2", "InstallPrefixPath": "Applications", "PackageFileName": "x.pkg", "InstallDate": Date()], format: .binary, options: 0) }
        var s = SystemSource { _, _ in throw Unreadable("nobody is asked") }
        s.list = { _ in ["a.bom", "a.plist", "b.plist"] }
        s.file = { receipt($0.hasSuffix("a.plist") ? "com.example.x" : "com.apple.pkg.XProtectPlistConfigData_10_15.16U4440") }
        #expect(try SystemLists.packages(s) == [SystemItem("com.example.x", ["version": "1.2", "into": "/Applications", "file": "x.pkg"])])
    }

    @Test func usersAndGroupsAreRead() throws {
        func text(_ all: [[String: [String]]]) -> String { String(decoding: try! PropertyListSerialization.data(fromPropertyList: all.map { r in Dictionary(uniqueKeysWithValues: r.map { ("dsAttrTypeStandard:" + $0.key, $0.value) }) }, format: .xml, options: 0), as: UTF8.self) }
        #expect(try Directory.users(text([["RecordName": ["_example", "alias"], "UniqueID": ["399"], "PrimaryGroupID": ["20"], "NFSHomeDirectory": ["/var/empty"], "UserShell": ["/usr/bin/false"], "RealName": ["Example Service"], "IsHidden": ["1"]]]))
            == [SystemItem("_example", ["uid": "399", "gid": "20", "home": "/var/empty", "shell": "/usr/bin/false", "name": "Example Service", "hidden": "yes"])])
        #expect(try Directory.groups(text([["RecordName": ["admin"], "PrimaryGroupID": ["80"], "GroupMembership": ["root", "macos", "helper"]], ["RecordName": ["empty"], "PrimaryGroupID": ["81"]]]))
            == [SystemItem("admin", ["gid": "80", "members": "helper macos root"]), SystemItem("empty", ["gid": "81"])])
        #expect(throws: Unreadable.self) { try Directory.users("dscl: error") }
    }

    @Test func certificatesAreNamesAndHashes() throws {
        let hash = "CA76F031ECFC2226215FAA7A5B05B8D9A931F0A1F93DC117A4555CE4F58E92DA"
        func one(_ name: String) -> String { "SHA-256 hash: \(hash)\nSHA-1 hash: 3D9511D293C24C47BB41F17748E402F9136C7CBF\nkeychain: \"/Library/Keychains/System.keychain\"\nversion: 256\nclass: 0x80001000 \nattributes:\n    \"alis\"<blob>=\"x\"\n    \"cenc\"<uint32>=0x00000003 \n    \"labl\"<blob>=\(name)\n" }
        let all = Certificates.list(one("\"com.apple.systemdefault\"") + one("\"Example CA\"") + one("0xC3A9  \"\\303\\251\""))
        #expect(all.map(\.id) == ["Example CA ca76f031ecfc", "\\303\\251 ca76f031ecfc"] && all[0].facts == ["name": "Example CA", "sha256": hash.lowercased()])

        let trust = "Number of trusted certs = 2\nCert 0: Example CA\n   Number of trust settings : 2\n   Trust Setting 0:\n      Policy OID            : SSL\n      Allowed Error         : Host name mismatch\n      Result Type           : kSecTrustSettingsResultTrustRoot\n   Trust Setting 1:\n      Policy OID            : Code Signing\n      Result Type           : kSecTrustSettingsResultDeny\nCert 1: Other CA\n   Number of trust settings : 0\n"
        #expect(try Certificates.trust(ExecResult(status: 0, output: trust, errors: "")) == [SystemItem("Example CA", ["for": "Code Signing denied, SSL trusted"]), SystemItem("Other CA", ["for": "everything"])])
        #expect(try Certificates.trust(ExecResult(status: 1, output: "", errors: "SecTrustSettingsCopyCertificates: No Trust Settings were found.\n")).isEmpty)
        #expect(throws: Unreadable.self) { try Certificates.trust(ExecResult(status: 1, output: "", errors: "no")) }
    }

    /// The empty answer is a real one; the other is assumed, for it needs root. What is in a payload must not be kept.
    @Test func profilesKeepNoContents() throws {
        #expect(try SystemLists.profiles("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\">\n<dict/>\n</plist>\n").isEmpty)
        #expect(try SystemLists.profiles("There are no configuration profiles installed in the system domain\n").isEmpty)
        let p: [String: Any] = ["_computerlevel": [["ProfileIdentifier": "com.example.wifi", "ProfileDisplayName": "Office", "ProfileUUID": "U1", "ProfileItems": [["PayloadType": "com.apple.wifi.managed", "PayloadContent": ["Password": "never-told"]]]]]]
        let all = try SystemLists.profiles("some words\n" + String(decoding: PropertyListSerialization.data(fromPropertyList: p, format: .xml, options: 0), as: UTF8.self))
        #expect(all == [SystemItem("com.example.wifi", ["name": "Office", "contents": "com.apple.wifi.managed", "uuid": "U1"])] && !"\(all)".contains("never-told"))
        #expect(throws: Unreadable.self) { try SystemLists.profiles("profiles: this command requires root privileges") }
    }

    /// The words of socketfilterfw are real, those of pfctl assumed, for it needs root.
    @Test func theFirewallIsRead() {
        #expect(["Firewall is enabled. (State = 1)", "Firewall is disabled. (State = 0)", "Firewall has block all state set to disabled.", "Firewall stealth mode is on", "Stealth mode disabled", "Automatically allow built-in signed software ENABLED.\nAutomatically allow downloaded signed software DISABLED."].map(Firewall.onOff)
            == ["on", "off", "off", "on", "off", "on/off"])
        #expect(Firewall.applications("Total number of apps = 3 \n1 : /System/Library/CoreServices/AirPlay Receiver.app/Contents/MacOS/AirPlay Receiver \n             (Allow incoming connections)\n2 : /Applications/Example One.app \n             (Allow incoming connections)\n3 : /Applications/Two.app \n             (Block incoming connections)\n")
            == [SystemItem("/Applications/Example One.app", ["incoming": "allowed"]), SystemItem("/Applications/Two.app", ["incoming": "blocked"])])
        #expect(Firewall.rules("scrub-anchor \"com.apple/*\" all fragment reassemble\nanchor \"com.apple/*\" all\nblock drop quick from any to 10.0.0.5\n") == [SystemItem("rule block drop quick from any to 10.0.0.5")])
    }

    @Test func networkSettingsAreReadWithoutAccounts() throws {
        let p: [String: Any] = ["NetworkServices": [
            "U1": ["UserDefinedName": "Ethernet", "Interface": ["DeviceName": "en0", "Type": "Ethernet"], "IPv4": ["ConfigMethod": "DHCP"], "DNS": ["ServerAddresses": ["1.1.1.1", "9.9.9.9"]],
                   "Proxies": ["HTTPSEnable": 1, "HTTPSProxy": "10.0.0.5", "HTTPSPort": 8080, "HTTPEnable": 0, "HTTPProxy": "old", "FTPPassive": 1]],
            "U2": ["UserDefinedName": "Office", "Interface": ["Type": "PPP"], "PPP": ["AuthName": "never-told", "AuthPassword": "never-told"], "IPv4": ["ConfigMethod": "Manual", "Addresses": ["10.1.1.2"]], "__INACTIVE__": 1]]]
        let data = try PropertyListSerialization.data(fromPropertyList: p, format: .binary, options: 0)
        var s = SystemSource { _, _ in throw Unreadable("nobody is asked") }
        s.file = { _ in data }
        let all = try NetworkSettings.services(s)
        #expect(all == [SystemItem("Ethernet", ["interface": "en0", "address": "dhcp", "dns": "1.1.1.1 9.9.9.9", "proxies": "https 10.0.0.5:8080"]), SystemItem("Office", ["interface": "PPP", "address": "10.1.1.2", "switched off": "yes"])])
        s.file = { _ in nil }
        #expect(throws: Unreadable.self) { try NetworkSettings.services(s) }
        #expect(try NetworkSettings.extensions(s).isEmpty)
    }

    /// Objects as macOS 27.4 writes them, with the same names of classes and keys.
    @Test func networkExtensionsAreRead() throws {
        let a = NSKeyedArchiver(requiringSecureCoding: false)
        a.setClassName("NEConfiguration", for: Archived.self); a.setClassName("NEContentFilter", for: ArchivedFilter.self); a.setClassName("NEFilterProviderConfiguration", for: ArchivedProvider.self)
        a.setClassName("NEVPN", for: ArchivedVPN.self); a.setClassName("NESomethingNew", for: ArchivedNew.self)
        a.encode(1, forKey: "Version")
        a.encode(Archived(["Name": "Wall", "Application": "com.example.wall", "Identifier": UUID() as NSUUID, "ContentFilter": ArchivedFilter(["Enabled": true, "Provider": ArchivedProvider(["DataProviderBundleIdentifier": "com.example.wall.ext", "Password": "never-told"])])]), forKey: "D5FBF5F3-D433-4B1B-8471-A3B3DE075492")
        a.encode(Archived(["Name": "Office", "Application": "com.example.vpn", "VPN": ArchivedVPN(["Enabled": false, "Protocol": ArchivedNew([:])])]), forKey: "AE5878DB-6D55-4F9A-B1AD-E35061D5AE04")
        a.encode(Archived(["Name": "com.apple.preferences.application-firewall", "Application": "com.apple.ALF.ApplicationFirewall", "ContentFilter": ArchivedFilter(["Enabled": true])]), forKey: "30F7F2DC-B960-4827-A9E6-E6D253DA0162")
        a.finishEncoding()
        let all = try NetworkSettings.extensions(a.encodedData)
        #expect(all == [SystemItem("vpn com.example.vpn \"Office\"", ["name": "Office", "enabled": "no"]), SystemItem("filter com.example.wall", ["name": "Wall", "enabled": "yes", "extension": "com.example.wall.ext"])])
        #expect(throws: Unreadable.self) { try NetworkSettings.extensions(Data("other".utf8)) }
    }

    @Test func portsOfMacOSThatChangeAreLeftOut() throws {
        #expect(ListeningPorts.item("tcp", "*", 22, program: "/sbin/launchd")?.id == "tcp *:22" && ListeningPorts.item("tcp", "127.0.0.1", 631, program: "/usr/sbin/cupsd") == nil)
        #expect(ListeningPorts.item("tcp", "*", 49152, program: "/usr/libexec/rapportd") == nil && ListeningPorts.item("udp", "*", 5353, program: "/usr/sbin/mDNSResponder") == nil)
        #expect(ListeningPorts.item("tcp", "127.0.0.1", 50123, program: "/Applications/X.app/X")?.id == ListeningPorts.item("tcp", "127.0.0.1", 60001, program: "/Applications/X.app/X")?.id)
        #expect(ListeningPorts.item("udp", "*", 500, program: "/opt/x")?.id == "udp *:500" && ListeningPorts.item("udp", "*", 51000, program: "/opt/x") == nil)
        // A real one of this process.
        let fd = socket(AF_INET, SOCK_STREAM, 0); defer { close(fd) }
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
        withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        // Other packages may be tested at the same time, by the same program and with servers of their own.
        func mine() -> [SystemItem] { ListeningPorts.read(of: getpid()).filter { $0.id.hasPrefix("tcp 127.0.0.1:") } }
        #expect(mine().isEmpty)
        listen(fd, 1)
        #expect(mine().count == 1 || isOfMacOS(SecureInput.path(getpid())))
    }

    // MARK: Databases

    private func database(_ words: String) throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("viy test #\(UUID().uuidString)?.db").path
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        #expect(sqlite3_open(path, &db) == SQLITE_OK && sqlite3_exec(db, words, nil, nil, nil) == SQLITE_OK)
        return path
    }

    /// Assumed columns: the database is closed to everyone without Full Disk Access.
    @Test func permissionsAreReadOrUnknown() throws {
        let system = try database("CREATE TABLE access (service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER, indirect_object_identifier TEXT DEFAULT 'UNUSED'); INSERT INTO access VALUES ('kTCCServiceSystemPolicyAllFiles','com.example.x',0,2,'UNUSED'), ('kTCCServiceAccessibility','com.example.x',0,0,'UNUSED');")
        let user = try database("CREATE TABLE access (service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER, indirect_object_identifier TEXT); INSERT INTO access VALUES ('kTCCServiceAppleEvents','com.example.x',0,2,'com.apple.finder');")
        defer { [system, user].forEach { try? FileManager.default.removeItem(atPath: $0) } }
        #expect(try Databases.permissions(system: system, user: user) == [SystemItem("Accessibility com.example.x", ["answer": "denied"]), SystemItem("SystemPolicyAllFiles com.example.x", ["answer": "allowed"]), SystemItem("AppleEvents com.example.x → com.apple.finder (user)", ["answer": "allowed"])])
        #expect(try Databases.permissions(system: system, user: "/nowhere/TCC.db").count == 2)
        chmod(system, 0)
        #expect { try Databases.permissions(system: system, user: user) } throws: { ($0 as? Unreadable)?.why.contains("Full Disk Access") == true }
        #expect(!FileManager.default.fileExists(atPath: "/nowhere/TCC.db"))
    }

    /// Tables as in the published source of authd; the real file is only for root.
    @Test func rightsAreRead() throws {
        let path = try database("""
        CREATE TABLE rules (id INTEGER PRIMARY KEY, name TEXT, type INTEGER, class INTEGER, 'group' TEXT);
        CREATE TABLE mechanisms (id INTEGER PRIMARY KEY, plugin TEXT, param TEXT, privileged INTEGER);
        CREATE TABLE mechanisms_map (r_id INTEGER, m_id INTEGER, ord INTEGER); CREATE TABLE delegates_map (r_id INTEGER, d_id INTEGER, ord INTEGER);
        INSERT INTO rules VALUES (1,'system.login.console',1,3,NULL),(2,'com.example.right',1,1,'admin'),(3,'com.example.rule',2,2,NULL);
        INSERT INTO mechanisms VALUES (1,'builtin','prelogin',0),(2,'ExamplePlugin','check',1); INSERT INTO mechanisms_map VALUES (1,2,1),(1,1,0); INSERT INTO delegates_map VALUES (3,2,0);
        """)
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(try Databases.rights(path) == [SystemItem("com.example.right", ["kind": "user", "group": "admin"]), SystemItem("com.example.rule", ["kind": "rule", "rules": "com.example.right"]), SystemItem("system.login.console", ["kind": "mechanisms", "steps": "builtin:prelogin ExamplePlugin:check,privileged"])])
        #expect(throws: Unreadable.self) { try Databases.rights("/nowhere") }
    }

    @Test func aProgramThatFailsIsAReason() {
        func why(_ r: ExecResult) -> String? { do { _ = try SystemSource(run: { _, _ in r }).output("/x/tool", "a", seconds: 3); return nil } catch { return (error as? Unreadable)?.why } }
        #expect(why(ExecResult(status: 0, output: "fine", errors: "")) == nil)
        #expect(why(ExecResult(status: 1, output: "", errors: "first\ntool: needs root\n")) == "tool failed with 1: tool: needs root")
        #expect(why(ExecResult(status: 137, output: "", errors: "", timedOut: true)) == "tool did not answer in 3 s")
        #expect(why(ExecResult(status: 0, output: "", errors: "", truncated: true)) == "tool wrote too much")
    }

    @Test func aProgramThatFailsIsAskedOnceMore() throws {
        final class Asked: @unchecked Sendable { var times = 0 }
        func ask(_ answers: [ExecResult]) -> (output: String?, times: Int) {
            let a = Asked(), s = SystemSource(run: { _, _ in a.times += 1; return answers[min(a.times, answers.count) - 1] })
            return (try? s.output("/x/tool", seconds: 3, others: [4]), a.times)
        }
        let bad = ExecResult(status: 247, output: "", errors: "DS Error: -14071"), good = ExecResult(status: 0, output: "fine", errors: "")
        #expect(ask([bad, good]) == ("fine", 2) && ask([bad]) == (nil, 2) && ask([good]) == ("fine", 1))
        #expect(ask([ExecResult(status: 4, output: "none", errors: "")]) == ("none", 1))
        // Nobody waits twice for a program that hangs.
        #expect(ask([ExecResult(status: 137, output: "", errors: "", timedOut: true)]) == (nil, 1))
    }
}

/// One class can have only one name in an archive.
class Archived: NSObject, NSCoding {
    let values: [String: Any]
    init(_ v: [String: Any]) { values = v }
    required init?(coder: NSCoder) { nil }
    func encode(with c: NSCoder) { for (k, v) in values { if let b = v as? Bool { c.encode(b, forKey: k) } else { c.encode(v, forKey: k) } } }
}
class ArchivedFilter: Archived {}
class ArchivedProvider: Archived {}
class ArchivedVPN: Archived {}
class ArchivedNew: Archived {}
