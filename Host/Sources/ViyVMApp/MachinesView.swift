import SwiftUI
import ViyImageBuilder
import ViyCore
import ViyProtocol

struct MachinesView: View {
    @Bindable var desk: Desk
    private var machines: Machines { desk.machines }
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @AppStorage("settingsTab") private var tab = SettingsTab.general
    @AppStorage("connectHintHidden") private var hintHidden = false

    var body: some View {
        content
            .frame(minWidth: 700, minHeight: 300)
            .focusedSceneValue(\.desk, desk)
            .onChange(of: desk.network) { _, name in if let name { openWindow(id: "network", value: name); desk.network = nil } }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if let q = desk.questions.open.first { QuestionBar(question: q) { desk.questions.answer(q.id, $0) }.id(q.id) }
                    if let t = machines.transfer { transferBar(t) }
                    ForEach(machines.builds.filter { $0.runs && !$0.machine }) { b in buildBar(b) }
                    if !hintHidden, machines.missing == nil { connectHint }
                }
            }
            .toolbar {
                ToolbarItem(placement: .status) { Text(tr("%1 of %2 places taken", machines.taken, Machines.limit)).foregroundStyle(.secondary).padding(.horizontal, 8) }
                ToolbarItem(placement: .primaryAction) {
                    Button { desk.sheet = .create } label: { Label(tr("Create"), systemImage: "plus").labelStyle(.titleAndIcon) }.help(tr("Create a virtual machine")).disabled(machines.missing != nil)
                }
            }
            .sheet(item: $desk.sheet) { s in
                switch s {
                case .create: CreateSheet(machines: machines, sheet: $desk.sheet)
                case .images: ImagesSheet(machines: machines, sheet: $desk.sheet)
                case .build: BuildSheet(machines: machines, sheet: $desk.sheet)
                case .copy(let name): NameSheet(machines: machines, kind: .copy(name))
                case .move(let name): MoveSheet(machines: machines, name: name)
                case .makeImage(let name): NameSheet(machines: machines, kind: .image(name))
                case .configure(let name): ConfigSheet(machines: machines, name: name)
                case .update(let name): UpdateSheet(machines: machines, name: name)
                case .rules(let name): RulesSheet(name: name)
                case .details(let name): DetailsSheet(machines: machines, id: name)
                }
            }
            .alert(tr("Stop “%1”?", desk.stopping?.name ?? ""), isPresented: present($desk.stopping), presenting: desk.stopping) { m in
                Button(tr("Save State and Stop")) { Task { await machines.save(m.name) } }
                Button(tr("Stop"), role: .destructive) { Task { await machines.stop(m.name) } }
                Button(tr("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: { _ in Text(tr("The agent's work will be interrupted. If you save the state, the next start goes on from the same place; otherwise unsaved changes may be lost.")) }
            .alert(tr("Start “%1” without the saved state?", desk.forgetting?.name ?? ""), isPresented: present($desk.forgetting), presenting: desk.forgetting) { m in
                Button(tr("Start Afresh"), role: .destructive) { Task { await machines.start(m.name, fresh: true) } }
                Button(tr("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: { _ in Text(tr("The saved state will be deleted, and macOS will start as after a power cut. What was open and not saved will be gone.")) }
            .alert(tr("Start “%1” with little free space?", desk.crowded?.name ?? ""), isPresented: present($desk.crowded), presenting: desk.crowded) { m in
                Button(tr("Start")) { Task { await machines.start(m.name, window: m.needsSetup) } }
                Button(tr("Cancel"), role: .cancel) {}
            } message: { _ in Text(tr("Less than 20 GB is free on the disk of this Mac where the machine lies. If it fills up, the machine will get errors when it writes, and may lose data.")) }
            .alert(tr("Discard the unfinished machine “%1”?", desk.discarding?.name ?? ""), isPresented: present($desk.discarding), presenting: desk.discarding) { m in
                Button(tr("Discard"), role: .destructive) { Task { await machines.discardBuild(m.name) } }
                Button(tr("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: { _ in Text(tr("What has been installed will be deleted. The downloaded macOS file will stay.")) }
            .alert(tr("Delete “%1” permanently?", desk.deleting?.name ?? ""), isPresented: present($desk.deleting), presenting: desk.deleting) { m in
                Button(tr("Delete Permanently"), role: .destructive) { Task { await machines.delete(.vms, m.name) } }
                Button(tr("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: { _ in Text(tr("The virtual machine and all its data will be deleted. This can't be undone. The password of its user stays in Passwords.")) }
            .alert(tr("Install guest tools in “%1”?", desk.tools?.name ?? ""), isPresented: present($desk.tools), presenting: desk.tools) { m in
                Button(tr("Start with the Disk")) { Task { await machines.start(m.name, tools: true) } }
                Button(tr("Cancel"), role: .cancel) {}
            } message: { _ in Text(tr("The machine will start with the disk ViyVM Guest Tools. Open it there, and in Terminal run sudo with the file install.sh from this disk.")) }
            .alert(tr("“%1” did not shut down", machines.stubborn?.name ?? ""), isPresented: Binding(get: { machines.stubborn != nil }, set: { if !$0 { machines.stubborn = nil } }), presenting: machines.stubborn) { s in
                Button(tr("Force Stop"), role: .destructive) { Task { await machines.stop(s.name, force: true) } }
                Button(tr("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: { s in Text(tr("%1\n\nA forced stop is like a power cut: unsaved changes will be lost.", s.why)) }
            .alert(tr("“%1” wants to open folders of this Mac", machines.strange?.name ?? ""), isPresented: Binding(get: { machines.strange != nil }, set: { if !$0 { machines.strange = nil } }), presenting: machines.strange) { s in
                Button(tr("Start Without Them")) { Task { await machines.answer(s, share: false) } }
                Button(tr("Share and Start")) { Task { await machines.answer(s, share: true) } }
                Button(tr("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: { s in
                Text(tr("These folders are in the settings of the machine, but not in the list of folders that machines may have on this Mac:\n\n%1\n\nIf you share them, every machine whose settings name them can open them.",
                        s.folders.map { "\(ShellWord.told($0.path))\($0.writable ? " (\(tr("for writing too")))" : "")" }.joined(separator: "\n")))
            }
            // A sheet has its own alert; two at once would hide each other.
            .problems(machines, when: desk.sheet == nil)
    }

    private func present(_ m: Binding<Machine?>) -> Binding<Bool> { Binding(get: { m.wrappedValue != nil }, set: { if !$0 { m.wrappedValue = nil } }) }

    @ViewBuilder private var content: some View {
        if let folder = machines.missing {
            ContentUnavailableView {
                Label(tr("The folder with virtual machines is missing"), systemImage: "externaldrive.badge.questionmark")
            } description: { Text(tr("%1\nIf it is on an external disk, connect it.", folder.path)) } actions: {
                Button(tr("Choose Another Folder…")) { Task { await machines.chooseHome() } }
            }
        } else if let folder = machines.closed {
            ContentUnavailableView {
                Label(tr("ViyVM may not read the folder with virtual machines"), systemImage: "lock")
            } description: { Text(tr("%1\nIf it is on an external disk, allow it in System Settings > Privacy & Security > Files & Folders.", folder.path)) } actions: {
                Button(tr("Choose Another Folder…")) { Task { await machines.chooseHome() } }
            }
        } else if machines.loaded, machines.list.isEmpty {
            ContentUnavailableView {
                Label(tr("No virtual machines yet"), systemImage: "desktopcomputer")
            } actions: {
                Button(tr("Create Machine…")) { desk.sheet = .create }.buttonStyle(.borderedProminent)
                if machines.images.isEmpty { Button(tr("Build macOS Image…")) { desk.sheet = .build } }
            }
        } else { table }
    }

    private var table: some View {
        Table(machines.list, selection: $desk.selection) {
            TableColumn(tr("Name")) { m in Label(m.name, systemImage: machines.isBuilding(m.name) || m.trouble == .making ? "hammer" : m.trouble != nil ? "externaldrive.badge.xmark" : "desktopcomputer").foregroundStyle(m.trouble == nil ? .primary : .secondary).help(machines.isBuilding(m.name) ? tr("A temporary machine for building an image: you can stop it in the Images window") : m.name) }.width(min: 130, ideal: 200)
            TableColumn("macOS") { m in Text(m.os ?? "—").foregroundStyle(m.os == nil ? .secondary : .primary) }.width(min: 55, ideal: 65)
            TableColumn(tr("Status")) { m in
                HStack {
                    StateLabel(machine: m)
                    if m.lowSpace, m.trouble == nil {
                        let text = tr("Less than 20 GB is free on the disk where this machine lies")
                        Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(.orange).imageScale(.small).help(text).accessibilityLabel(text)
                    }
                    if let text = m.networkText {
                        Image(systemName: m.network?.offline == true ? "network.slash" : "network").foregroundStyle(m.network?.words == nil ? Color.secondary : .orange).imageScale(.small)
                            .help(text).accessibilityLabel(text)
                    }
                }
            }.width(min: 185, ideal: 210)
            TableColumn("") { m in buttons(m) }.width(min: 185, ideal: 195)
        }
        .contextMenu(forSelectionType: String.self) { names in
            MachineMenu(desk: desk, machine: desk.machine(names.first))
        } primaryAction: { ids in if let m = desk.machine(ids.first) { act(m) } }
    }

    private func act(_ m: Machine) {
        switch m.main {
        case .start: desk.act(.start, m)
        case .resume: desk.act(.resume, m)
        case .show: desk.act(.show, m)
        case .hide: desk.act(.hide, m)
        case .details: desk.act(.info, m)
        case .none: break
        }
    }

    @ViewBuilder private func makingButtons(_ b: BuildItem, _ m: Machine) -> some View {
        if b.runs { Button(tr("Stop")) { Task { await machines.stopBuild(b.name) } }.help(tr("You can continue later from the last finished step")).accessibilityLabel(tr("Stop %1", b.name)) } else {
            // Its temporary machine was left running, so it already has one of the two places.
            let ownRuns = machines.list.contains { $0.name == Builder.vmName(b.name) && $0.runs }
            Button(tr("Continue")) { Task { _ = await machines.build(b.name, ["--continue"], machine: true) } }.disabled(machines.full && !ownRuns)
            Button { desk.discarding = m } label: { Image(systemName: "trash") }.help(tr("Discard…")).accessibilityLabel(tr("Discard…"))
        }
        Button { desk.act(.info, m) } label: { Image(systemName: "info.circle") }.help(tr("Get Info")).accessibilityLabel(tr("Get Info"))
    }

    private func buttons(_ m: Machine) -> some View {
        HStack {
            Spacer()
            if let b = m.build { makingButtons(b, m) } else { usualButtons(m) }
        }
        .buttonStyle(.bordered).controlSize(.small)
    }

    @ViewBuilder private func usualButtons(_ m: Machine) -> some View {
            switch m.main {
            case .start:
                let title = Desk.title(.start, m)
                Button(title) { act(m) }.disabled(machines.full).accessibilityLabel("\(title) \(m.name)")
                    .help(machines.full ? tr("macOS allows no more than two running virtual machines. Stop one first.") : m.state == .saved ? tr("Go on in the background from the place where the machine was saved") : tr("Start in the background"))
            case .resume: Button(tr("Continue")) { act(m) }.help(tr("Go on from where the machine was paused")).accessibilityLabel("\(tr("Continue")) \(m.name)")
            case .show: Button(tr("Show")) { act(m) }.help(tr("Show Screen")).accessibilityLabel(tr("Show the screen of %1", m.name))
            case .hide: Button(tr("Hide")) { act(m) }.help(tr("Hide the screen; the machine goes on working")).accessibilityLabel(tr("Hide the screen of %1", m.name))
            case .details: Button(tr("Details")) { act(m) }.accessibilityLabel(m.trouble == nil ? tr("Details of the failure of %1", m.name) : tr("Get Info"))
            case .none: ProgressView().controlSize(.small)
            }
            if m.canStop, !machines.isBuilding(m.name) {
                Button { desk.act(.stop, m) } label: { Image(systemName: "stop.fill") }.help(tr("Stop")).accessibilityLabel(tr("Stop %1", m.name))
            }
            Menu { MachineMenu(desk: desk, machine: m) } label: { Image(systemName: "ellipsis") }.menuIndicator(.hidden).fixedSize().accessibilityLabel(tr("More actions for %1", m.name))
    }

    private func transferBar(_ t: Transfer) -> some View {
        HStack {
            Text(t.moving ? tr("Moving “%1” to another disk", t.name) : tr("Copying the disk of “%1”", t.name)).lineLimit(1)
            ProgressView(value: t.share).frame(width: 120).controlSize(.small)
            Text(tr("%1 %", Int(t.share * 100))).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button(tr("Cancel")) { machines.cancelTransfer() }.buttonStyle(.link)
        }
        .padding(.horizontal, 14).padding(.vertical, 8).background(.bar)
    }

    private func buildBar(_ b: BuildItem) -> some View {
        HStack {
            Text(tr("Building the image “%1”: %2", b.name, b.text)).lineLimit(1)
            ProgressView(value: b.progress).frame(width: 120).controlSize(.small)
            Spacer()
            Button(tr("Images…")) { desk.sheet = .images }.buttonStyle(.link)
        }
        .padding(.horizontal, 14).padding(.vertical, 8).background(.bar)
    }

    private var connectHint: some View {
        HStack {
            Text(tr("Agent not connected yet?")).foregroundStyle(.secondary)
            Button(tr("Connect Claude Code…")) { tab = .agents; openSettings() }.buttonStyle(.link)
            Spacer()
            Button { hintHidden = true } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help(tr("Don't show again")).accessibilityLabel(tr("Hide the hint"))
        }
        .padding(.horizontal, 14).padding(.vertical, 8).background(.bar)
    }
}

struct StateLabel: View {
    var machine: Machine
    var body: some View {
        Label { Text(machine.stateText) } icon: { Image(systemName: symbol).foregroundStyle(color).imageScale(.small) }
            .help(machine.error?.message ?? machine.savedAt.map { tr("State saved %1", Speech.date($0)) } ?? machine.stateText)
    }
    private var symbol: String {
        if let b = machine.build { return b.runs ? "circle.dotted" : "exclamationmark.triangle.fill" }
        if machine.trouble != nil { return "questionmark.circle" }
        if machine.needsSetup, machine.state == .stopped { return "person.crop.circle.badge.questionmark" }
        return switch machine.state {
        case .guestReady: "circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .stopped: "circle"
        case .saved: "pause.circle"
        case .paused: "pause.circle.fill"
        default: "circle.dotted"
        }
    }
    private var color: Color {
        if let b = machine.build { return b.runs ? .yellow : .red }
        if machine.trouble != nil { return .secondary }
        if machine.needsSetup, machine.state == .stopped { return .blue }
        return switch machine.state {
        case .guestReady: machine.personInControl ? .orange : .green
        case .failed: .red
        case .stopped: .secondary
        case .saved: .blue
        default: .yellow
        }
    }
}

extension View {
    func problems(_ machines: Machines, when: Bool = true) -> some View {
        alert(machines.problem?.title ?? "", isPresented: Binding(get: { when && machines.problem != nil }, set: { if !$0 { machines.problem = nil } }), presenting: machines.problem) { _ in
            Button(tr("OK")) {}
        } message: { Text($0.text) }
    }
}
