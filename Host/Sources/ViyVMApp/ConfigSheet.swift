import SwiftUI
import ViyCore
import ViyProtocol

/// What the sheet shows of a machine, read from its folder.
struct Configured: Equatable, Sendable {
    var settings: VMSettings
    var cpus, memory: ClosedRange<Int>
    var diskSize, diskTaken: Int64
    var saved = false
    /// The disk is bigger than macOS there knows; `hasOldDisk`: the one from before is still there.
    var growing = false, hasOldDisk = false, canGrow = true

    init(_ b: VMBundle) {
        settings = VMSettings(b); cpus = VMSettings.cpuRange(b); memory = VMSettings.memoryRange(b); diskSize = b.diskSize; diskTaken = b.diskTaken; saved = b.savedAt != nil
        growing = b.meta.growth != nil; hasOldDisk = FileManager.default.fileExists(atPath: b.oldDisk.path); canGrow = b.meta.toolsCan?.contains(Capability.growDisk.rawValue) == true
    }
}

struct ConfigSheet: View {
    var machines: Machines
    var name: String
    @Environment(\.dismiss) private var dismiss
    @State private var now: Configured?
    @State private var new: VMSettings?
    @State private var asking = false
    @State private var growing = false
    @State private var takingBack = false
    @State private var busy = false
    @State private var badScreen = false
    @State private var size = 0

    init(machines: Machines, name: String, now: Configured? = nil) { self.machines = machines; self.name = name; _now = State(initialValue: now); _new = State(initialValue: now?.settings) }

    private var isOff: Bool { machines.list.first { $0.id == name }?.isStill == true }
    private var changed: Bool { new != nil && new != now?.settings }

    var body: some View {
        Form {
            if let now, let s = Binding($new) {
                if !isOff { Label(tr("To change the settings, switch the machine off."), systemImage: "info.circle") }
                else if now.saved { Label(tr("The machine has a saved state, which only fits the present settings."), systemImage: "info.circle") }
                Group { hardware(now, s); screen(s); network(s); shares(s) }.disabled(!isOff || busy)
            } else { ProgressView() }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top) { Text(tr("Settings of “%1”", name)).font(.headline).frame(maxWidth: .infinity).padding(.top, 12) }
        .safeAreaInset(edge: .bottom) {
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                if isOff {
                    Button(tr("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(now?.saved == true ? tr("Discard the State and Save…") : tr("Save")) { if now?.saved == true { asking = true } else { save() } }.keyboardShortcut(.defaultAction).disabled(!changed || badScreen || busy)
                } else { Button(tr("Done")) { dismiss() }.keyboardShortcut(.defaultAction) }
            }.padding().background(.bar)
        }
        .frame(width: 520, height: 620)
        .task(id: isOff) { if now == nil || !changed { await read() } }
        .alert(tr("Discard the saved state of “%1”?", name), isPresented: $asking) {
            Button(tr("Discard and Save"), role: .destructive) { save() }
            Button(tr("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { Text(tr("What was open there and not saved will be gone, and macOS will start as after a power cut.")) }
        .sheet(isPresented: $growing) { if let now { GrowSheet(now: now, size: $size) { grow() } } }
        .alert(tr("Put the old disk back?"), isPresented: $takingBack) {
            Button(tr("Put Back"), role: .destructive) { act { await machines.takeBackDisk(name) } }
            Button(tr("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { Text(tr("All that was written in the machine since its disk grew will be lost.")) }
        .problems(machines, when: !growing)
    }

    // MARK: Sections

    private func hardware(_ now: Configured, _ s: Binding<VMSettings>) -> some View {
        Section(tr("Hardware")) {
            Picker(tr("Processors"), selection: s.cpus) { ForEach(HardwareFields.steps(Array(now.cpus), s.wrappedValue.cpus, upTo: now.cpus.upperBound), id: \.self) { Text("\($0)").tag($0) } }
            Picker(selection: s.memoryGB) {
                ForEach(HardwareFields.steps([4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128].filter { $0 >= now.memory.lowerBound }, s.wrappedValue.memoryGB, upTo: now.memory.upperBound), id: \.self) { Text(tr("%1 GB", $0)).tag($0) }
            } label: {
                Text(tr("Memory"))
                if s.wrappedValue.memoryGB * 4 > NewVM.memoryLimitGB * 3 { Text(tr("More than three quarters of the memory of this Mac, which may get slow.")).foregroundStyle(.orange) }
            }
            LabeledContent {
                if now.growing { if now.hasOldDisk { Button(tr("Put the Old One Back…")) { takingBack = true } } } else { Button(tr("Make Bigger…")) { size = 0; growing = true }.disabled(!now.canGrow || changed) }
            } label: {
                Text(tr("Disk"))
                Text(tr("Takes %1, can grow to %2", Speech.size(now.diskTaken), Speech.size(now.diskSize)))
                if now.growing { Text(tr("macOS in the machine will take the new space at its next start.")) }
                else if !now.canGrow { Text(tr("To make the disk bigger, start the machine first and update its guest tools.")) }
            }
        }
    }

    private func screen(_ s: Binding<VMSettings>) -> some View {
        Section(tr("Screen and Sound")) {
            ScreenPicker(size: s.display, bad: $badScreen)
            Toggle(isOn: s.retina) { Text("Retina"); Text(tr("Twice as many pixels each way, as on the screens of Macs. The size stays.")) }
            Toggle(isOn: s.sound) { Text(tr("Sound")); Text(tr("Play what the machine plays on this Mac. The microphone stays off.")) }
        }
    }

    private func network(_ s: Binding<VMSettings>) -> some View {
        Section(tr("Network")) {
            Picker(selection: s.network) {
                Text(tr("Usual")).tag(NetworkMode.usual)
                Text(tr("Under control")).tag(NetworkMode.control)
                Text(tr("Off")).tag(NetworkMode.off)
            } label: {
                Text(tr("Mode"))
                if s.wrappedValue.network == .control { Text(tr("At every start ViyVM can watch the connections, slow them down and change DNS answers.")) }
            }
            LabeledContent {
                HStack { Text(s.wrappedValue.mac).monospaced().textSelection(.enabled); Button(tr("New address")) { s.wrappedValue.mac = MachineIdentity.randomMAC() } }
            } label: { Text(tr("MAC address")); if s.wrappedValue.mac != now?.settings.mac { Text(tr("The machine will get another IP address.")) } }
        }
    }

    private func shares(_ s: Binding<VMSettings>) -> some View {
        Section {
            ForEach(s.shares, id: \.name) { $f in
                HStack {
                    VStack(alignment: .leading) {
                        Text(f.name)
                        Text(f.isThere ? (f.path as NSString).abbreviatingWithTildeInPath : tr("The folder is not there: %1", f.path)).font(.callout).foregroundStyle(f.isThere ? Color.secondary : .orange).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Picker(tr("Access"), selection: $f.writable) { Text(tr("Only reading")).tag(false); Text(tr("Reading and writing")).tag(true) }.labelsHidden().fixedSize()
                    Button { s.wrappedValue.shares.removeAll { $0.name == f.name } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help(tr("Stop sharing")).accessibilityLabel(tr("Stop sharing %1", f.name))
                }
            }
            HStack { Spacer(); Button(tr("Add a Folder…")) { Task { await addFolder(s) } } }
        } header: { Text(tr("Shared Folders")) } footer: {
            VStack(alignment: .leading) {
                Text(tr("In the machine they are in /Volumes/My Shared Files."))
                if s.wrappedValue.shares.contains(where: \.writable) { Text(tr("Programs in the machine, also those that an agent starts, will be able to change and delete files in the folders for writing.")).foregroundStyle(.orange) }
            }.foregroundStyle(.secondary)
        }
    }

    // MARK: Actions

    private func addFolder(_ s: Binding<VMSettings>) async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.message = tr("A folder of this Mac for the machine to see"); panel.prompt = tr("Add")
        guard await panel.begin() == .OK, let url = panel.url, !s.wrappedValue.shares.contains(where: { $0.path == url.standardizedFileURL.path }) else { return }
        s.wrappedValue.shares.append(SharedFolder(url, besides: s.wrappedValue.shares))
    }

    private func read() async {
        let home = Home.current()
        guard let b = try? await blocking({ [name] in try Configured(home.open(.vms, name)) }) else { return }
        now = b; new = b.settings
    }

    private func act(_ job: @escaping @MainActor () async -> Bool) { busy = true; Task { let done = await job(); await read(); busy = false; _ = done } }

    private func save() {
        guard let new else { return }
        busy = true
        Task { if await machines.configure(name, new, discardState: now?.saved == true) { dismiss() }; busy = false }
    }
    private func grow() { let gb = size; act { await machines.growDisk(name, toGB: gb, discardState: now?.saved == true) } }
}

/// Its own question: this is done at once, and Cancel in the window behind can't undo it.
struct GrowSheet: View {
    var now: Configured
    @Binding var size: Int
    var grow: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var sizes: [Int] { [64, 100, 128, 256, 512, 1024, 2048].filter { Int64($0) * 1_000_000_000 > now.diskSize + 8_000_000_000 } }

    var body: some View {
        Form {
            Section {
                LabeledContent(tr("Now"), value: Speech.size(now.diskSize))
                Picker(tr("New size"), selection: $size) { ForEach(sizes, id: \.self) { Text(tr("%1 GB", $0)).tag($0) } }
            } header: { Text(tr("Make the Disk Bigger")) } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr("On this Mac the disk takes only as much as is written on it. A disk can't be made smaller again."))
                    Text(tr("This is done at once: Cancel in the settings does not undo it. macOS in the machine takes the new space at its next start, and until then the old disk is kept."))
                    if now.saved { Text(tr("The saved state will be discarded: what was open there and not saved will be gone.")).foregroundStyle(.orange) }
                }.foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button(tr("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(now.saved ? tr("Discard the State and Make Bigger") : tr("Make Bigger")) { grow(); dismiss() }.disabled(size == 0)
            }.padding()
        }
        .frame(width: 440).fixedSize(horizontal: false, vertical: true)
        .onAppear { size = sizes.first ?? 0 }
    }
}
