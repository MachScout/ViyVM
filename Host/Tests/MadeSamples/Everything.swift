import Foundation
import Testing
import ViyTest

/// Made by `viy make-test` on 2025-12-25 from what was done with `viy` in the VM test-2 (macOS 27.0).
/// It takes files of this Mac; elsewhere their paths may be others.
@Suite(.vm(.fromEnvironment(default: #"my "own" image"#), network: true)) struct MailTests {
    let vm = VM.current

    @Test func `default`() async throws {
        try await vm.install(URL(filePath: "/Volumes/Work/Mail.app"))
        try await vm.copy(URL.homeDirectory.appending(path: "a.txt"), to: "~/a.txt", replace: true)
        try await vm.grant(.fullDiskAccess, to: "com.example.Mail")
        try await vm.revoke(.networkFilter, from: "com.example.Mail")
        try await vm.network.set(.preset(.badWifi), .online, .delay(20), .loss(1.5), .bandwidth(down: 100))
        try await vm.network.block("a.example.com", port: 443, how: .drop)
        try await vm.network.block("b.example.com")
        try await vm.network.dns("c.example.com", .notFound)
        try await vm.network.dns("d.example.com", .addresses(["10.0.0.1"]))
        // The agent also set: answers of DNS 30 ms later. The library has nothing for that.
        try await vm.conditions.set(.language("uk", everywhere: true), .region("UA"), .timeZone("Europe/Kyiv"), .time("2027-03-28 01:59:50"), .freeSpace(megabytes: 201))
        #expect(try await vm.run(#"defaults write com.example.Mail note "a\b""#).status == 0)
        #expect(try await vm.run(program: "/usr/bin/touch", ["/tmp/a b"], timeout: 90).status == 0)
        #expect(try await vm.run("installer -pkg /tmp/a.pkg -target /", asRoot: true, timeout: 60).status == 0)

        let mail = try await vm.launch("Mail")
        #expect(try await vm.run("(nc -l 8080; touch /tmp/c2.done) > /tmp/c2.log 2>&1 &").status == 0)
        try await vm.launch("com.apple.TextEdit")
        let inboxWindow = mail.window("Inbox")
        try await inboxWindow.button("New").click(within: 20)
        try await inboxWindow.row("Olena").doubleClick()
        try await inboxWindow.row("Olena").element(.image).first.rightClick()
        try await inboxWindow.element(.group, containing: "Head").click()
        let settingsWindow = mail.window(id: "settings")
        try await settingsWindow.button("Add")[2].click()
        try await settingsWindow.element(id: "x").click()
        try await settingsWindow.row()[3].click()
        try await settingsWindow.element("Switch", name: "On").click()
        try await vm.menuItem("Delete…").click()
        try await mail.menuBar.menuItem("Print…").press()
        let clock = vm.app("Clock")
        try await clock.element("MenuBarItem").click()
        try await vm.dialog(containing: "would like to access").button("Allow").click()
        // No element was found at this place. A click by coordinates misses as soon as something moves, and the agent had scrolled
        // before it.
        try await vm.click(x: 640, y: 400.5)
        try await inboxWindow.element(.cell, name: "a").drag(to: inboxWindow.element(.outline, id: "folders"))
        try await inboxWindow.element(.slider, id: "volume").set(0.5)
        try await inboxWindow.checkBox(id: "on").set(true)
        try await inboxWindow.textArea(id: "text").type("Line 1\nLine 2\t\"end\"")
        try await vm.paste("Grüße")
        try await vm.type("abc")
        try await inboxWindow.element(.comboBox, id: "to").paste("long", within: 30)
        try await inboxWindow.textField(id: "user").typeCredential("mail", .username)
        try await vm.typeCredential("mail", .named("code"), submit: true)
        try await vm.keys("cmd+s", "return")
        try await vm.chooseFile("~/b.txt", within: 20)
        // A person worked in the VM here.
        try await inboxWindow.button("Send").expect(.focused)
        try await vm.network.reset()
        try await vm.network.allow("a.example.com", "b.example.com")
        try await vm.conditions.set(.region("PL", everywhere: true))
        try await vm.conditions.reset()
        try await vm.conditions.set(.appearance(.dark), .accent(.pink), .textCorrections(false), .moreContrast(), .lessMotion(false), .lessTransparency(), .textSize(.huge))

        try await inboxWindow.expect(.exists)
        try await inboxWindow.checkBox(id: "on").expect(.value(1))
        try await inboxWindow.text(id: "sum").expect(.value(containing: "12"))
        try await settingsWindow.button(id: "x").expect(.gone)
        try await vm.expect(.window(of: "Mail", titled: "Sent"))
        try await vm.expect(.gone(.window(titled: "Error", id: "e")))
        try await mail.expect(.active)
        try await clock.expect(.running)
        try await vm.expect(.text("Done", in: Rect(x: 1, y: 2, width: 3, height: 4)))
        try await vm.expect(.gone(.text("Busy")))
        try await vm.expect(.event(.windowOpened, app: "Mail"))
        try await vm.expect(.event(.menuClosed))
        try await vm.expect(.connection(to: "*.example.com"))
        try await vm.expect(.lookup("example.com"))
        try await vm.expect(run: "test -e ~/'my note.txt'")
        try await vm.expect(run: "test ! -e /tmp/x")
        try await vm.expect(run: "ls", output: "a")
        try await vm.expect(run: "test -e /tmp/c2.done", within: 60)
        try await vm.expect(run: #"grep -qiF -- 'it'\''s up' /tmp/c2.log"#)
    }
}
