import AppKit
import ApplicationServices
import SwiftUI

// A small application to be tested: every part that matters has an accessibilityIdentifier.
final class Probe: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    let name = NSTextField(), remember = NSButton(checkboxWithTitle: "Remember me", target: nil, action: nil), status = NSTextField(labelWithString: "nothing yet")
    let disk = NSTextField(labelWithString: "?"), accessibility = NSTextField(labelWithString: "?"), files = NSTextField(labelWithString: "?")
    lazy var save = button("Save", "save", #selector(saved))

    func button(_ title: String, _ id: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.setAccessibilityIdentifier(id)
        return b
    }

    func applicationDidFinishLaunching(_: Notification) {
        window.title = "Probe"; window.setAccessibilityIdentifier("main")
        name.placeholderString = "Name"; name.delegate = self; save.isEnabled = false
        for (view, id) in [(name, "name"), (remember, "remember"), (status, "status"), (disk, "disk"), (accessibility, "accessibility"), (files, "files")] as [(NSView, String)] { view.setAccessibilityIdentifier(id) }
        let rows = [[name, save], [remember, status], [button("Check permissions", "check", #selector(check)), disk], [NSTextField(labelWithString: "Accessibility:"), accessibility],
                    [button("Read Desktop", "desktop", #selector(desktop)), files], [button("Save later", "later", #selector(later)), NSView()]]
        let grid = NSGridView(views: rows)
        grid.setAccessibilityIdentifier("form"); grid.setAccessibilityElement(true); grid.setAccessibilityRole(.group)
        grid.translatesAutoresizingMaskIntoConstraints = false; grid.rowSpacing = 14; grid.columnSpacing = 14
        window.contentView!.addSubview(grid)
        NSLayoutConstraint.activate([grid.centerXAnchor.constraint(equalTo: window.contentView!.centerXAnchor), grid.centerYAnchor.constraint(equalTo: window.contentView!.centerYAnchor), name.widthAnchor.constraint(equalToConstant: 180), status.widthAnchor.constraint(greaterThanOrEqualToConstant: 160)])
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        check()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
    func controlTextDidChange(_: Notification) { save.isEnabled = !name.stringValue.isEmpty }

    @objc func saved() { status.stringValue = "saved \(name.stringValue)" + (remember.state == .on ? ", remembered" : "") }
    @objc func later() { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.status.stringValue = "saved later" } }
    /// Neither of these asks the person for anything.
    @objc func check() {
        disk.stringValue = (try? FileHandle(forReadingFrom: URL(filePath: "/Library/Application Support/com.apple.TCC/TCC.db"))) == nil ? "no full disk access" : "full disk access"
        accessibility.stringValue = AXIsProcessTrusted() ? "granted" : "not granted"
    }
    /// macOS asks the person the first time.
    @objc func desktop() {
        DispatchQueue.global().async {
            let ok = (try? FileManager.default.contentsOfDirectory(atPath: URL.desktopDirectory.path)) != nil
            DispatchQueue.main.async { self.files.stringValue = ok ? "read" : "refused" }
        }
    }
}

/// With `--menu-bar`: an application without a Dock icon, with what such ones are made of. Most of it has neither a name nor an identifier, on purpose.
final class MenuBarProbe: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate {
    final class Column: NSView { override var isFlipped: Bool { true } }
    struct Items: View {
        let told: (String) -> Void
        var body: some View {
            ScrollView { VStack(alignment: .leading) { ForEach(1..<41) { n in Button("Item \(n)") { told("Item \(n)") } } }.frame(maxWidth: .infinity) }.frame(width: 220, height: 120)
        }
    }
    /// Every row has the same button, as in the rules of LuLu.
    struct Cities: View {
        let told: (String) -> Void
        var body: some View {
            List(["Berlin", "Kyiv", "Lviv"], id: \.self) { city in HStack { Text(city); Spacer(); Button("Open") { told("Open \(city)") } } }.frame(width: 340, height: 120)
        }
    }
    static let programs = ["curl", "curl-b", "nc", "ssh"] + (1...20).map { "tool \($0)" }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let status = NSTextField(labelWithString: "nothing yet"), icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var alerts: [NSPanel] = []

    private func put(_ v: NSView, _ x: Double, _ y: Double, _ w: Double, _ h: Double, in place: NSView? = nil) { v.frame = NSRect(x: x, y: y, width: w, height: h); (place ?? window.contentView!).addSubview(v) }
    private func button(_ title: String, _ action: Selector = #selector(told)) -> NSButton { NSButton(title: title, target: self, action: action) }
    private func panel(_ title: String, _ level: NSWindow.Level, _ button: NSButton, at: NSPoint) -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: at.x, y: at.y, width: 260, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
        p.title = title; p.level = level; p.isReleasedWhenClosed = false; p.hidesOnDeactivate = false
        put(button, 80, 25, 100, 30, in: p.contentView!)
        return p
    }

    func applicationDidFinishLaunching(_: Notification) {
        window.title = "Menu Bar Probe"; window.contentView = Column()
        status.setAccessibilityIdentifier("told"); put(status, 20, 14, 400, 18)
        // The text stands beside the box and is not its title.
        for (i, text) in ["Allow DNS", "Allow Simulator"].enumerated() {
            put(NSButton(checkboxWithTitle: "", target: self, action: #selector(boxed)), 20, 44 + Double(i) * 26, 18, 18)
            put(NSTextField(labelWithString: text), 44, 44 + Double(i) * 26, 120, 18)
        }
        put(NSTextField(labelWithString: "Learning Mode"), 20, 100, 110, 18); put(NSSwitch(), 440, 97, 42, 24)
        for (i, title) in ["Cancel", "cancel"].enumerated() { put(button(title), 200 + Double(i) * 100, 44, 90, 28) }
        put(button("Add Rule…", #selector(modal)), 20, 130, 110, 28); put(button("Alerts", #selector(two)), 140, 130, 90, 28); put(button("Crash", #selector(crash)), 240, 130, 90, 28); put(button("Choose…", #selector(choose)), 340, 130, 100, 28)

        // Their frames go on after their words, as in the alerts of LuLu.
        for (i, title) in ["Always", "Once"].enumerated() { let b = NSButton(radioButtonWithTitle: title, target: self, action: #selector(told)); b.state = i == 0 ? .on : .off; put(b, 20, 316 + Double(i) * 24, 214, 18) }
        put(NSButton(checkboxWithTitle: "Regex?", target: self, action: #selector(told)), 270, 316, 214, 18)

        let rows = Column(frame: NSRect(x: 0, y: 0, width: 200, height: 40 * 30)), area = NSScrollView()
        for n in 1...40 { put(button("Row \(n)"), 10, Double(n - 1) * 30, 100, 26, in: rows) }
        area.documentView = rows; area.hasVerticalScroller = true
        put(area, 20, 180, 220, 120); put(NSHostingView(rootView: Items { [status] in status.stringValue = $0 }), 270, 180, 220, 120)

        // Longer than the screen, with one chosen that leaves the first ones above its edge.
        let choices = NSPopUpButton()
        choices.addItems(withTitles: (1...60).map { "Choice \($0)" }); choices.selectItem(at: 39)
        choices.target = self; choices.action = #selector(chosen); choices.setAccessibilityIdentifier("choices"); put(choices, 520, 14, 140, 26)
        let table = NSTableView(), around = NSScrollView()
        for (id, width) in [("program", 200.0), ("button", 90)] { let c = NSTableColumn(identifier: .init(id)); c.title = id; c.width = width; table.addTableColumn(c) }
        table.dataSource = self; table.delegate = self; table.rowHeight = 26; around.documentView = table; around.hasVerticalScroller = true
        put(around, 520, 50, 340, 230); put(NSHostingView(rootView: Cities { [status] in status.stringValue = $0 }), 520, 290, 340, 120)

        let menu = NSMenu()
        for title in ["Rules…", "Settings…"] { menu.addItem(withTitle: title, action: #selector(picked), keyEquivalent: "").target = self }
        icon.button?.title = "Prb"; icon.menu = menu
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }

    func numberOfRows(in _: NSTableView) -> Int { Self.programs.count }
    func tableView(_: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard column?.identifier.rawValue == "button" else { return NSTextField(labelWithString: Self.programs[row]) }
        let b = button("list", #selector(listed)); b.tag = row
        return b
    }
    @objc func listed(_ b: NSButton) { status.stringValue = "list of \(Self.programs[b.tag])" }
    @objc func chosen(_ p: NSPopUpButton) { status.stringValue = p.titleOfSelectedItem ?? "" }

    @objc func told(_ b: NSButton) { status.stringValue = b.title }
    @objc func picked(_ i: NSMenuItem) { status.stringValue = i.title }
    @objc func boxed(_ b: NSButton) { status.stringValue = "\(b.frame.minY < 60 ? "DNS" : "Simulator") \(b.state == .on ? "on" : "off")" }
    @objc func crash() { fatalError("on purpose") }
    @objc func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.begin { [status] in status.stringValue = $0 == .OK ? "chose \(p.url!.path)" : "chose nothing" }
    }
    @objc func modal() {
        let p = panel("Add Rule", .modalPanel, button("Close", #selector(done)), at: NSPoint(x: 200, y: 500))
        NSApp.runModal(for: p); p.close()
    }
    @objc func done(_ b: NSButton) { NSApp.stopModal(); told(b) }
    /// Two of the same kind with the same title and the same button, over everything else.
    @objc func two() {
        alerts = [100.0, 800].map { panel("Probe Alert", .popUpMenu, button("Block", #selector(blocked)), at: NSPoint(x: $0, y: 120)) }
        alerts.forEach { $0.orderFrontRegardless() }
    }
    @objc func blocked(_ b: NSButton) { status.stringValue = b.window === alerts[0] ? "blocked left" : "blocked right"; b.window?.close() }
}

/// With `--notes`: keeps a setting and a document, for tests of updates. One built with `ProbeForgets` in its Info.plist loses the setting.
final class NotesProbe: NSObject, NSApplicationDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 160), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let info = Bundle.main.infoDictionary ?? [:], file = URL.homeDirectory.appending(path: "probe-note.txt")
    let sounds = NSButton(checkboxWithTitle: "Sounds", target: nil, action: nil), note = NSTextField(), saved = NSTextField(labelWithString: "nothing yet")

    func applicationDidFinishLaunching(_: Notification) {
        if info["ProbeForgets"] as? Bool == true { UserDefaults.standard.removeObject(forKey: "sounds") }
        sounds.state = UserDefaults.standard.bool(forKey: "sounds") ? .on : .off
        sounds.target = self; sounds.action = #selector(switched)
        note.stringValue = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let version = NSTextField(labelWithString: info["CFBundleShortVersionString"] as? String ?? "?"), save = NSButton(title: "Save", target: self, action: #selector(write))
        for (view, id) in [(version, "version"), (sounds, "sounds"), (note, "note"), (save, "save"), (saved, "saved")] as [(NSView, String)] { view.setAccessibilityIdentifier(id) }
        let grid = NSGridView(views: [[version, sounds], [note, save], [saved, NSView()]])
        grid.translatesAutoresizingMaskIntoConstraints = false; grid.rowSpacing = 14; grid.columnSpacing = 14
        window.title = "Probe Notes"; window.setAccessibilityIdentifier("notes"); window.contentView!.addSubview(grid)
        NSLayoutConstraint.activate([grid.centerXAnchor.constraint(equalTo: window.contentView!.centerXAnchor), grid.centerYAnchor.constraint(equalTo: window.contentView!.centerYAnchor), note.widthAnchor.constraint(equalToConstant: 180)])
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    @objc func switched() { UserDefaults.standard.set(sounds.state == .on, forKey: "sounds") }
    @objc func write() { saved.stringValue = (try? Data(note.stringValue.utf8).write(to: file)) == nil ? "failed" : "saved" }
}

let app = NSApplication.shared, inMenuBar = CommandLine.arguments.contains("--menu-bar")
let probe: NSObject & NSApplicationDelegate = inMenuBar ? MenuBarProbe() : CommandLine.arguments.contains("--notes") ? NotesProbe() : Probe()
app.setActivationPolicy(inMenuBar ? .accessory : .regular)
let menu = NSMenu(), item = NSMenuItem(), own = NSMenu()
own.addItem(withTitle: "Quit Probe", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
item.submenu = own; menu.addItem(item); app.mainMenu = menu
app.delegate = probe
app.run()
