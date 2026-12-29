import AppKit
import ViyCore
import ViyProtocol

/// Hidden, it keeps the size of the guest's screen even if this Mac's screen is smaller.
private final class GuestWindow: NSWindow {
    var free = true
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { free ? frame : super.constrainFrameRect(frame, to: screen) }
}

/// The strip on top, and below it the guest's screen as large as fits without changing its shape.
private final class ScreenArea: NSView {
    let strip: Strip, view: NSView, guest: NSSize
    init(strip: Strip, view: NSView, guest: NSSize) {
        self.strip = strip; self.view = view; self.guest = guest
        super.init(frame: NSRect(x: 0, y: 0, width: guest.width, height: guest.height + Strip.height))
        wantsLayer = true; layer?.backgroundColor = .black
        addSubview(view); addSubview(strip)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        strip.frame = NSRect(x: 0, y: bounds.height - Strip.height, width: bounds.width, height: Strip.height)
        let room = NSSize(width: bounds.width, height: max(1, bounds.height - Strip.height))
        let scale = min(room.width / guest.width, room.height / guest.height)
        let size = NSSize(width: (guest.width * scale).rounded(), height: (guest.height * scale).rounded())
        view.frame = NSRect(x: ((room.width - size.width) / 2).rounded(), y: ((room.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    }
}

/// The window with the VM's screen. It only watches until the person takes control, and closing it never stops the VM.
@MainActor final class ScreenWindow: NSObject, NSWindowDelegate, NSToolbarDelegate, NSMenuDelegate, NSMenuItemValidation {
    let window: NSWindow
    private(set) var shown = false
    private let name: String, view: GuestView, strip = Strip(), guest: NSSize
    private let toggle = NSSwitch()
    private let actions = NSMenu(), passwords = NSMenu()
    private weak var host: VMHost?
    private var hint: Task<Void, Never>?
    private var filming: NSToolbarItem?
    private lazy var log = EventsWindow(name: name)
    private(set) lazy var questions = QuestionPanel()

    init(name: String, view: GuestView, width: Int, height: Int) {
        self.name = name; self.view = view; guest = NSSize(width: width, height: height)
        let area = ScreenArea(strip: strip, view: view, guest: guest)
        window = GuestWindow(contentRect: area.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.title = name
        window.contentView = area
        window.contentMinSize = NSSize(width: 480, height: 300 + Strip.height)
        window.collectionBehavior = [.fullScreenPrimary]
        window.acceptsMouseMovedEvents = true
        window.delegate = self
        let bar = NSToolbar(identifier: "screen")
        bar.delegate = self; bar.displayMode = .iconOnly; bar.allowsUserCustomization = false
        window.toolbar = bar; window.toolbarStyle = .unified
        window.setContentSize(area.frame.size)
        window.makeFirstResponder(view)
        toggle.target = self; toggle.action = #selector(toggled); toggle.refusesFirstResponder = true
        toggle.setAccessibilityLabel(Self.controlTitle)
        strip.onButton = { [weak self] in self?.stripPressed() }
        view.onRefused = { [weak self] in self?.showHint() }
        view.onPerson = { [weak self] in self?.host?.personActed() }
        view.onEscape = { [weak self] in self?.host?.releaseControl("by the person") }
        fill(actions)
    }

    func attach(_ host: VMHost) { self.host = host; update() }

    /// After the language was changed.
    func relabel() {
        toggle.setAccessibilityLabel(Self.controlTitle)
        fill(actions)
        if let bar = window.toolbar {
            while !bar.items.isEmpty { bar.removeItem(at: 0) }
            for (i, id) in toolbarDefaultItemIdentifiers(bar).enumerated() { bar.insertItem(withItemIdentifier: id, at: i) }
        }
        if NSApp.mainMenu != nil { NSApp.mainMenu = mainMenu() }
        log.relabel()
        questions.relabel()
        update()
    }

    /// Questions of agents to the person. They are shown also while the window of the VM is hidden.
    func show(questions all: [Question]) {
        questions.over = { [weak self] in self.flatMap { $0.shown ? $0.window : nil } }
        questions.onAnswer = { [weak self] in self?.host?.policy?.answer($0, $1) }
        questions.update(all)
    }

    // MARK: Showing

    func show() {
        if !shown {
            shown = true
            NSApp.setActivationPolicy(.regular)
            NSApp.applicationIconImage = Self.icon(name)
            NSApp.mainMenu = mainMenu()
            (window as? GuestWindow)?.free = false
            fit()
        }
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil); NSApp.activate()
    }

    func hide() {
        host?.releaseControl("the window was hidden")
        guard shown else { return }
        // A full screen window has to leave its space first.
        if window.styleMask.contains(.fullScreen) { hideAfterFullScreen = true; return window.toggleFullScreen(nil) }
        shown = false
        window.orderOut(nil)
        if !log.shown { NSApp.setActivationPolicy(.accessory) }
    }

    private var hideAfterFullScreen = false
    func windowDidExitFullScreen(_ notification: Notification) { if hideAfterFullScreen { hideAfterFullScreen = false; hide() } }

    func showEvents() {
        guard let host else { return }
        NSApp.setActivationPolicy(.regular)
        if NSApp.mainMenu == nil { NSApp.mainMenu = mainMenu() }
        log.show(host.events)
        log.onClose = { [weak self] in if self?.shown != true { NSApp.setActivationPolicy(.accessory) } }
    }

    /// One pixel of the guest to one point, or less where this Mac's screen is too small.
    private func fit() {
        guard let room = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: guest.width, height: guest.height + Strip.height))
        let extra = frame.height - guest.height
        let scale = min(1, room.width / guest.width, (room.height - extra) / guest.height)
        window.setContentSize(NSSize(width: (guest.width * scale).rounded(), height: (guest.height * scale).rounded() + Strip.height))
        window.center()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { leave(); return false }
    @objc private func leave() { hide() }

    // MARK: Control

    func update() {
        guard let host else { return }
        let phase = host.control.phase(), held = host.control.held, paused = host.state == .paused
        if held { hint?.cancel(); hint = nil }
        // Keys and clicks for a paused VM would wait, and come all at once later.
        if view.personMay != (held && !paused) { view.personMay = held && !paused }
        if !held { view.capturesSystemKeys = false }
        toggle.state = held ? .on : .off
        toggle.isEnabled = host.state == .running || host.state == .guestReady || paused && held
        showFilming(host.recorder?.url)
        // A strange network must not look like a fault of what is tested.
        window.subtitle = host.network?.rules.words.map { tr("Network: %1", $0) } ?? ""
        strip.show(Strip.look(phase, hint: hint != nil, shortcuts: view.capturesSystemKeys, paused: paused))
    }

    @objc private func toggled() {
        guard let host else { return }
        if host.control.held { host.releaseControl("by the person") } else { host.takeControl() }
        window.makeFirstResponder(view)
        update()
    }

    private func stripPressed() {
        guard let host else { return }
        if case .returning = host.control.phase() { host.personActed(); update() } else if host.state == .paused { return hold() } else { host.releaseControl("by the person") }
        window.makeFirstResponder(view)
    }

    func showHint() {
        // Repeated clicks leave the hint alone.
        guard hint == nil, host?.state != .paused else { return }
        hint = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.hint = nil; self?.update()
        }
        update()
    }

    // MARK: Toolbar and menus

    static var controlTitle: String { tr("Control from This Mac") }
    private static let control = NSToolbarItem.Identifier("control"), picture = NSToolbarItem.Identifier("picture"), film = NSToolbarItem.Identifier("film"), more = NSToolbarItem.Identifier("more")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.control, Self.picture, Self.film, Self.more] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func image(_ symbol: String, _ text: String) -> NSImage? { NSImage(systemSymbolName: symbol, accessibilityDescription: text) }
        switch id {
        case Self.control:
            let item = NSToolbarItem(itemIdentifier: id)
            toggle.controlSize = .small
            let row = NSStackView(views: [NSTextField(labelWithString: Self.controlTitle), toggle])
            row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
            item.view = row; item.label = Self.controlTitle
            item.toolTip = tr("While you are in control, the agent's input and commands are paused")
            return item
        case Self.picture:
            let item = NSToolbarItem(itemIdentifier: id), text = tr("Save Screenshot…")
            item.image = image("camera", text); item.label = text; item.toolTip = text; item.isBordered = true
            item.target = self; item.action = #selector(savePicture)
            return item
        case Self.film:
            let item = NSToolbarItem(itemIdentifier: id)
            item.isBordered = true; item.target = self; item.action = #selector(record)
            filming = item; showFilming(nil)
            return item
        case Self.more:
            let item = NSMenuToolbarItem(itemIdentifier: id), text = tr("More Actions")
            item.image = image("ellipsis.circle", text); item.label = text; item.toolTip = text
            item.menu = actions; item.showsIndicator = false
            return item
        default: return nil
        }
    }

    private func item(_ title: String, _ action: Selector?, _ symbol: String? = nil, key: String = "", _ mask: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mask; i.target = target ?? self
        i.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        return i
    }

    private func fill(_ menu: NSMenu) {
        // A menu can hang on one item only: the old one lets go of the accounts first.
        for i in menu.items { i.submenu = nil }
        let typing = item(tr("Type a Password"), nil, "key")
        if menu === actions { passwords.delegate = self; typing.submenu = passwords } else { typing.isHidden = true }
        menu.items = [
            item(tr("Actual Size"), #selector(actualSize), "1.magnifyingglass", key: "0"),
            item(tr("Full Screen"), #selector(fullScreen), "arrow.up.left.and.arrow.down.right", key: "f", [.command, .control]),
            item(tr("Pass System Shortcuts to the Machine"), #selector(systemKeys), "keyboard"),
            typing,
            item(tr("Event Log"), #selector(openLog), "list.bullet.rectangle", key: "l"),
            .separator(),
            item(tr("Pause"), #selector(hold), "pause"),
            item(tr("Save State and Stop"), #selector(saveState), "pause.circle"),
            item(tr("Stop Machine…"), #selector(stop), "stop.circle"),
        ]
    }

    private func mainMenu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) { let i = NSMenuItem(), m = NSMenu(title: title); m.items = items; i.submenu = m; bar.addItem(i) }
        // The first menu carries the name of the program.
        add(name, [item(tr("Hide Screen"), #selector(leave), key: "q")])
        let machine = NSMenu(); fill(machine)
        let items = machine.items; machine.items = []
        add(tr("Machine"), [item(Self.controlTitle, #selector(toggled), key: "k", [.command, .option]), item(tr("Save Screenshot…"), #selector(savePicture), key: "s"), item(Self.recordTitle(false), #selector(record), key: "r"), .separator()] + items)
        add(tr("Window"), [item(tr("Close"), #selector(NSWindow.performClose(_:)), key: "w", target: nil), item(tr("Minimize"), #selector(NSWindow.performMiniaturize(_:)), key: "m", target: nil)])
        bar.items.last?.submenu?.items.forEach { $0.target = nil }
        return bar
    }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        let held = host?.control.held == true, runs = host?.state == .running || host?.state == .guestReady, paused = host?.state == .paused
        switch i.action {
        case #selector(systemKeys): i.state = view.capturesSystemKeys ? .on : .off; return held && !paused
        case #selector(toggled): i.state = held ? .on : .off; return runs || paused && held
        case #selector(hold): i.title = paused ? tr("Continue") : tr("Pause"); return runs || paused
        case #selector(stop), #selector(saveState): return runs || paused
        case #selector(record): i.title = Self.recordTitle(host?.recorder != nil); return runs || host?.recorder != nil
        case #selector(actualSize): return !window.styleMask.contains(.fullScreen)
        default: return true
        }
    }

    @objc private func actualSize() { fit() }
    @objc private func fullScreen() { window.toggleFullScreen(nil) }
    @objc private func systemKeys() { view.capturesSystemKeys.toggle(); update() }
    @objc private func openLog() { showEvents() }

    // MARK: Recording

    static func recordTitle(_ running: Bool) -> String { running ? tr("Stop Recording the Screen") : tr("Record the Screen") }

    private func showFilming(_ file: URL?) {
        let text = Self.recordTitle(file != nil)
        guard let item = filming, item.label != text else { return }
        let red = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
        let image = NSImage(systemSymbolName: file == nil ? "record.circle" : "stop.circle.fill", accessibilityDescription: text)
        item.image = file == nil ? image : image?.withSymbolConfiguration(red)
        item.label = text; item.toolTip = file.map { "\(text): \($0.lastPathComponent)" } ?? text
    }

    @objc private func record() {
        guard let host else { return }
        Task {
            do {
                if host.recorder == nil { _ = try await host.startRecording(.init()) } else {
                    let film = try await host.stopRecording()
                    NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: film.path)])
                }
            } catch { tell(tr("The recording failed"), error) }
        }
    }

    @objc private func savePicture() {
        guard let host else { return }
        Task {
            do {
                // Taken before the dialog: the screen of a VM at work does not wait.
                let png = try await host.screenshot(.init()).png
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.png]
                panel.nameFieldStringValue = "\(name) \(Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))).png"
                guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
                try png.write(to: url)
            } catch { tell(tr("Couldn't save the screenshot"), error) }
        }
    }

    // MARK: Passwords

    /// The accounts are read when the menu opens. Only their names and fields come here.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === passwords else { return }
        func note(_ text: String) { let i = NSMenuItem(title: text, action: nil, keyEquivalent: ""); i.isEnabled = false; menu.items = [i] }
        guard let host, host.control.held else { return note(tr("Turn control on first")) }
        do {
            let accounts = try host.credentials.list()
            guard !accounts.isEmpty else { return note(tr("No accounts yet. Add them in ViyVM: Window → Passwords")) }
            menu.items = accounts.map { a in
                let i = NSMenuItem(title: a.account, action: nil, keyEquivalent: ""), fields = NSMenu()
                fields.items = a.fields.map { f in
                    let x = item(f, #selector(typePassword)); x.representedObject = [a.account, f]; return x
                }
                i.submenu = fields
                return i
            }
        } catch { note((error as? ViyError)?.message ?? tr("The accounts are not available")) }
    }

    @objc private func typePassword(_ sender: NSMenuItem) {
        guard let host, let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        host.personActed()
        Task {
            if FieldCheck(host) == .impossible, Credential.isSecret(pair[1]) {
                guard await ask(tr("Type the password?"), tr("This machine has no guest tools, so ViyVM can't see which field is active. If it is not a password field, the password will be visible on the screen."), tr("Type Anyway")) else { return }
            }
            do {
                try await CredentialMethods.typeForPerson(TypeCredentialRequest(account: pair[0], field: pair[1]), host)
            } catch { tell(tr("Not typed"), error) }
        }
    }

    // MARK: Pausing and stopping

    @objc private func hold() {
        guard let host else { return }
        let on = host.state != .paused
        Task { do { try await Control.$trusted.withValue(true) { try await on ? host.pause() : host.resume() } } catch { tell(on ? tr("Couldn't pause") : tr("The machine did not go on"), error) } }
    }

    @objc private func saveState() {
        guard let host else { return }
        Task { do { try await host.save() } catch { tell(tr("Couldn't save the state"), error) } }
    }

    @objc private func stop() {
        guard let host else { return }
        Task {
            // Nobody is asked when no one works there.
            if host.idle < 60 || host.state != .guestReady {
                guard await ask(tr("Stop “%1”?", name), tr("The agent's work will be interrupted. Unsaved changes may be lost. To go on later from the same place, choose “Save State and Stop” in the menu."), tr("Stop")) else { return }
            }
            do { try await host.stop(force: false) } catch {
                guard await ask(tr("“%1” did not shut down", name), tr("%1\n\nA forced stop is like a power cut: unsaved changes will be lost.", (error as? ViyError)?.message ?? "\(error)"), tr("Force Stop")) else { return }
                do { try await host.stop(force: true) } catch { tell(tr("Couldn't stop"), error) }
            }
        }
    }

    private func ask(_ title: String, _ text: String, _ action: String) async -> Bool {
        let a = NSAlert()
        a.messageText = title; a.informativeText = text; a.alertStyle = .warning
        a.addButton(withTitle: action).hasDestructiveAction = true
        a.addButton(withTitle: tr("Cancel")).keyEquivalent = "\u{1b}"
        // Return must not destroy anything.
        a.buttons[0].keyEquivalent = ""
        return await a.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    private func tell(_ title: String, _ error: any Error) {
        let a = NSAlert(), e = error as? ViyError
        a.messageText = title; a.informativeText = [e?.message ?? error.localizedDescription, e?.hint].compactMap { $0 }.joined(separator: "\n")
        a.beginSheetModal(for: window)
    }

    /// All VMs share one program, so its icon carries the name of the VM.
    static func icon(_ name: String) -> NSImage {
        let base = Bundle.main.image(forResource: "AppIcon") ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
        return NSImage(size: NSSize(width: 256, height: 256), flipped: false) { all in
            base.draw(in: all)
            let style = NSMutableParagraphStyle(); style.alignment = .center; style.lineBreakMode = .byTruncatingMiddle
            let band = NSRect(x: 20, y: 24, width: 216, height: 56)
            NSColor.black.withAlphaComponent(0.75).setFill(); NSBezierPath(roundedRect: band, xRadius: 14, yRadius: 14).fill()
            (name as NSString).draw(in: band.insetBy(dx: 8, dy: 9), withAttributes: [.font: NSFont.systemFont(ofSize: 30, weight: .semibold), .foregroundColor: NSColor.white, .paragraphStyle: style])
            return true
        }
    }
}
