import SwiftUI
import ViyCore

@main struct ViyVMApp: App {
    @State private var desk = Desk(Machines(), questions: .shared)
    @State private var accounts = Accounts()
    @AppStorage("settingsTab") private var tab = SettingsTab.general

    init() { AppLanguage.follow(); Questions.shared.watch() }

    var body: some Scene {
        // One window; closing it or quitting leaves the VMs alone, they are processes of their own.
        Window(tr("Virtual Machines"), id: "machines") {
            MachinesView(desk: desk).navigationTitle(tr("Virtual Machines")).task { Speech.listen { AppLanguage.follow() }; await desk.machines.watch() }
                #if DEBUG
                .task { await Self.picture(desk) }
                #endif
        }
        .defaultSize(width: 820, height: 440)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(tr("Create Machine…")) { desk.sheet = .create }.keyboardShortcut("n")
                Button(tr("Build macOS Image…")) { desk.sheet = .build }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button(tr("Images…")) { desk.sheet = .images }
            }
            CommandMenu(tr("Machine")) { MachineCommands() }
            CommandGroup(replacing: .help) { ConnectCommand(tab: $tab) }
        }
        Window(tr("Passwords"), id: "passwords") { PasswordsView(accounts: accounts) }
            .defaultSize(width: 700, height: 420).keyboardShortcut("p", modifiers: [.command, .option]).defaultLaunchBehavior(.suppressed)
        // One for each machine. It is not opened again by itself at the next start: its machine may be off or gone by then.
        WindowGroup(id: "network", for: String.self) { $name in if let name { NetworkWindow(desk: desk, watch: NetworkWatch(name)) } }
            .defaultSize(width: 1280, height: 700).restorationBehavior(.disabled).defaultLaunchBehavior(.suppressed)
        Settings { SettingsView(machines: desk.machines) }
    }
}

private struct ConnectCommand: View {
    @Binding var tab: SettingsTab
    @Environment(\.openSettings) private var openSettings
    var body: some View { Button(tr("Connect Claude Code…")) { tab = .agents; openSettings() } }
}

#if DEBUG
extension ViyVMApp {
    /// With VIY_WINDOW_PICTURE=<file> draws the window with its toolbar there every two seconds, and writes the menu bar beside it, for looking at.
    @MainActor static func picture(_ desk: Desk) async {
        let env = ProcessInfo.processInfo.environment
        guard let file = env["VIY_WINDOW_PICTURE"] else { return }
        func lines(_ m: NSMenu, _ indent: String = "") -> [String] {
            // As when it is opened: SwiftUI fills it in only then.
            m.delegate?.menuNeedsUpdate?(m); m.delegate?.menuWillOpen?(m); m.update(); m.delegate?.menuDidClose?(m)
            return m.items.flatMap { i in [i.isSeparatorItem ? indent + "—" : "\(indent)\(i.title)\(i.isEnabled ? "" : " (off)") \(i.keyEquivalent)"] + (i.submenu.map { lines($0, indent + "  ") } ?? []) }
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            if let name = env["VIY_PICK"], desk.selection == nil { desk.selection = name; NSApp.activate(); NSApp.windows.first { $0.toolbar != nil }?.makeKeyAndOrderFront(nil) }
            if let m = NSApp.mainMenu { try? lines(m).joined(separator: "\n").write(toFile: file + ".menu.txt", atomically: true, encoding: .utf8) }
            guard let all = NSApp.windows.first(where: { $0.isVisible && $0.toolbar != nil })?.contentView?.superview, let rep = all.bitmapImageRepForCachingDisplay(in: all.bounds) else { continue }
            all.cacheDisplay(in: all.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: file))
        }
    }
}
#endif

enum Sheet: Identifiable, Equatable {
    case create, images, build
    case copy(String), move(String), makeImage(String), details(String), configure(String), rules(String), update(String)
    var id: String { "\(self)" }
}
