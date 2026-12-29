import SwiftUI
import ViyCore
import ViyProtocol

enum SettingsTab: String { case general, newMachines, agents, rules }

struct SettingsView: View {
    var machines: Machines
    @AppStorage("settingsTab") private var tab = SettingsTab.general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings(machines: machines).tabItem { Label(tr("General"), systemImage: "gearshape") }.tag(SettingsTab.general)
            NewMachineSettings().tabItem { Label(tr("New Machines"), systemImage: "desktopcomputer") }.tag(SettingsTab.newMachines)
            AgentSettings().tabItem { Label(tr("Agents"), systemImage: "terminal") }.tag(SettingsTab.agents)
            RulesForm(name: nil).frame(height: 620).tabItem { Label(tr("Rules"), systemImage: "hand.raised") }.tag(SettingsTab.rules)
        }
        .frame(width: 540)
    }
}

struct GeneralSettings: View {
    var machines: Machines
    @State private var home = Home.current().url
    @State private var problem: String?

    var body: some View {
        Form {
            Picker(tr("Language"), selection: Binding(get: { Speech.shared.choice }, set: choose)) {
                Text(tr("As in the system")).tag(Speech.Choice.system)
                // Each in its own language, to be found by who can't read the other.
                Text(verbatim: "Українська").tag(Speech.Choice.uk)
                Text(verbatim: "English").tag(Speech.Choice.en)
            }
            Section {
                LabeledContent(tr("Main folder")) { Text(home.path).textSelection(.enabled).lineLimit(2).truncationMode(.middle) }
                HStack {
                    Spacer()
                    Button(tr("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([home]) }
                    Button(tr("Change…")) { Task { await machines.chooseHome(); home = Home.current().url } }.disabled(blocked != nil)
                }
            } footer: { Text(blocked ?? tr("Images, downloaded macOS files and machines are kept here. Changing the folder moves nothing.")).foregroundStyle(.secondary) }
            if !Home.isFromEnvironment {
                Section {
                    ForEach(machines.places.filter { !$0.main }) { p in
                        HStack {
                            Text(p.words).lineLimit(1).truncationMode(.middle).foregroundStyle(p.connected ? .primary : .secondary)
                            Spacer()
                            if !p.connected { Text(tr("Disk not connected")).foregroundStyle(.secondary) }
                            Button { Task { await machines.removeFolder(p.url) } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                                .help(tr("Take off the list; the files stay")).accessibilityLabel(tr("Take %1 off the list", p.words))
                        }
                    }
                    HStack { Text(tr("Other folders for machines")); Spacer(); Button(tr("Add a Folder…")) { Task { await machines.addFolder() } } }
                } footer: { Text(tr("For keeping machines on other disks too. A folder is chosen when a machine is created, copied or moved.")).foregroundStyle(.secondary) }
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .formStyle(.grouped).fixedSize(horizontal: false, vertical: true)
        .problems(machines)
    }

    /// Why the folder can't be changed now.
    private var blocked: String? {
        if Home.isFromEnvironment { return tr("The folder is given by VIY_HOME, so it can't be changed here.") }
        return machines.homeIsBusy ? tr("Something is running or being built in this folder. Stop it to choose another one.") : nil
    }

    private func choose(_ c: Speech.Choice) {
        do { try Speech.choose(c); AppLanguage.follow(); problem = nil } catch { problem = error.localizedDescription }
    }
}

/// The standard menus and panels of macOS take the language of the program when it starts.
enum AppLanguage {
    static func follow() {
        let c = Speech.shared.choice
        if c == .system { UserDefaults.standard.removeObject(forKey: "AppleLanguages") } else { UserDefaults.standard.set([c.rawValue], forKey: "AppleLanguages") }
    }
}

struct NewMachineSettings: View {
    @State private var hardware = (Preferences.read().newVM ?? NewVM()).fitted
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                HardwareFields(hardware: $hardware)
                ScreenPicker(size: $hardware.display)
            } footer: { Text(tr("For machines made from macOS as Apple gives it. A machine made from an image takes what the image has.")).foregroundStyle(.secondary) }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .formStyle(.grouped).fixedSize(horizontal: false, vertical: true)
        .onChange(of: hardware) { _, now in do { try Preferences.update { $0.newVM = now }; problem = nil } catch { problem = error.localizedDescription } }
    }
}

/// CPUs, memory and disk.
struct HardwareFields: View {
    @Binding var hardware: NewVM

    var body: some View {
        Picker(tr("Processors"), selection: $hardware.cpus) { ForEach(Array(2...max(2, NewVM.cpuLimit)), id: \.self) { Text("\($0)").tag($0) } }
        Picker(tr("Memory"), selection: $hardware.memoryGB) { ForEach(Self.steps([4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128], hardware.memoryGB, upTo: NewVM.memoryLimitGB), id: \.self) { Text(tr("%1 GB", $0)).tag($0) } }
        Picker(selection: $hardware.diskGB) { ForEach(Self.steps([64, 128, 256, 512, 1024], hardware.diskGB, upTo: NewVM.disks.upperBound), id: \.self) { Text(tr("%1 GB", $0)).tag($0) } } label: {
            Text(tr("Disk")); Text(tr("The most it can take. The file on this Mac holds only what is written."))
        }
    }

    /// The usual values that this Mac has, and the present one even when it is none of them.
    nonisolated static func steps(_ usual: [Int], _ now: Int, upTo limit: Int) -> [Int] { Set(usual.filter { $0 <= limit } + [now]).sorted() }
}

struct ScreenPicker: View {
    @Binding var size: ScreenSize
    /// Set while the person has typed a size that can't be used.
    var bad: Binding<Bool> = .constant(false)
    @State private var own: String?

    var body: some View {
        Picker(tr("Screen"), selection: Binding<ScreenSize?>(get: { own == nil ? size : nil }, set: { if let s = $0 { own = nil; size = s; bad.wrappedValue = false } else { own = "\(size)" } })) {
            ForEach(ScreenSize.usual + (ScreenSize.usual.contains(size) ? [] : [size]), id: \.self) { Text($0.words).tag($0 as ScreenSize?) }
            Divider()
            Text(tr("Other…")).tag(nil as ScreenSize?)
        }
        if let text = own {
            TextField(tr("Width and height"), text: Binding(get: { text }, set: { own = $0; if let s = try? ScreenSize(parsing: $0) { size = s; bad.wrappedValue = false } else { bad.wrappedValue = true } }), prompt: Text(verbatim: "1440x900"))
            if (try? ScreenSize(parsing: text)) == nil { Text(tr("Write it like 1440x900, from 800x600 to 7680x4320.")).font(.callout).foregroundStyle(.red) }
        }
    }
}

struct AgentSettings: View {
    @State private var copied = false

    /// Quoted for the shell only when it has to be.
    nonisolated static func command(_ viy: String) -> String {
        let plain = viy.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0)) }
        return "claude mcp add --scope user viy -- \(plain ? viy : ShellWord.quoted(viy)) mcp"
    }

    var body: some View {
        let command = Self.command(Programs.command.path)
        Form {
            Section {
                Text(command).font(.callout.monospaced()).textSelection(.enabled)
                HStack { Spacer(); Button(copied ? tr("Copied") : tr("Copy")) { copy(command); copied = true } }
            } header: { Text(tr("Connect Claude Code")); Text(tr("Run this once in Terminal; the tools are then there in all projects:")) } footer: {
                Text(tr("From then on the agent creates, starts and stops machines itself. The app may be closed for that.")).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).fixedSize(horizontal: false, vertical: true)
    }
}
