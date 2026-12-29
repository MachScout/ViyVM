import SwiftUI
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// A new machine: a copy of an image, or a clean macOS from Apple.
struct CreateSheet: View {
    enum From { case image, clean }
    var machines: Machines
    private let height: CGFloat
    @Binding var sheet: Sheet?
    @Environment(\.dismiss) private var dismiss
    @State private var from: From
    @State private var image = ""
    @State private var name = ""
    @State private var options = CopyOptions(start: true)
    @State private var ofImage: VMSettings?
    @State private var settings: VMSettings?
    @State private var wishes = BuildWishes()
    @State private var info: MacInfo?
    @State private var badScreen = false
    @State private var showHardware = false
    @State private var showMore = false
    @State private var busy = false

    init(machines: Machines, sheet: Binding<Sheet?>, from: From? = nil, open: Bool = false, height: CGFloat = 640) {
        self.machines = machines; self.height = height; _sheet = sheet
        _from = State(initialValue: from ?? (machines.images.isEmpty ? .clean : .image)); _showHardware = State(initialValue: open); _showMore = State(initialValue: open)
    }

    private var problem: String? { Machine.problem(name, taken: machines.list.map(\.name) + machines.builds.map(\.name)) }
    private var source: ImageItem? { machines.images.first { $0.name == image } }
    /// A saved state fits only the hardware it was saved with.
    private var bound: Bool { source?.savedAt != nil && options.state }
    private var ready: Bool {
        guard problem == nil, !badScreen, !busy else { return false }
        return from == .image ? !image.isEmpty && options.identity != nil : info != nil && wishes.license && !wishes.ecidIsBad && !machines.full
    }

    var body: some View {
        Form {
            Section {
                Picker(tr("From"), selection: $from) { Text(tr("An image")).tag(From.image); Text(tr("Clean macOS")).tag(From.clean) }.pickerStyle(.segmented)
                if from == .clean { MacPicker(wishes: $wishes, info: $info) } else if machines.images.isEmpty {
                    Text(tr("There are no images yet. Build the first one: “Build Image…”.")).foregroundStyle(.secondary)
                } else {
                    Picker(tr("Image"), selection: $image) {
                        ForEach(machines.images) { i in Text(i.os.map { "\(i.name) — macOS \($0)" } ?? i.name).tag(i.name) }
                    }
                }
                TextField(tr("Name"), text: $name)
                if let problem, !problem.isEmpty { Text(problem).font(.callout).foregroundStyle(.red) }
            }
            if from == .image { imageFields } else { cleanFields }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                if from == .image { if machines.images.isEmpty { Button(tr("Build Image…")) { sheet = .build } } else { Button(tr("Manage Images…")) { sheet = .images } } }
                Spacer()
                Button(tr("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Create")) { create() }.keyboardShortcut(.defaultAction).disabled(!ready)
                    .help(from == .clean && machines.full ? tr("Two machines are running already, and macOS allows no more. Stop one first.") : "")
            }.padding().background(.bar)
        }
        .frame(width: 520, height: height)
        .onAppear {
            name = Machine.freeName("vm", taken: machines.list.map(\.name) + machines.builds.map(\.name))
            if image.isEmpty { image = machines.images.first { $0.name.hasSuffix("-tools") }?.name ?? machines.images.first?.name ?? "" }
            wishes.hardware = (Preferences.read().newVM ?? NewVM()).fitted
        }
        .task(id: image) {
            let home = Home.current(), found = try? await blocking { [image] in try VMSettings(home.open(.images, image)) }
            if !Task.isCancelled { ofImage = found; settings = found }
        }
        .problems(machines)
    }

    @ViewBuilder private var imageFields: some View {
        PlacePicker(machines: machines, place: $options.place, source: image)
        CopyOptionsView(options: $options, udid: source?.udid, savedAt: source?.savedAt, full: machines.full, fromImage: true)
        if let s = Binding($settings) {
            Section(tr("Hardware"), isExpanded: $showHardware) {
                if bound { Text(tr("The saved state fits only the hardware of the image.")).foregroundStyle(.secondary) }
                Group {
                    Picker(tr("Processors"), selection: s.cpus) { ForEach(HardwareFields.steps(Array(2...max(2, NewVM.cpuLimit)), s.wrappedValue.cpus, upTo: NewVM.cpuLimit), id: \.self) { Text("\($0)").tag($0) } }
                    Picker(tr("Memory"), selection: s.memoryGB) { ForEach(HardwareFields.steps([4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128], s.wrappedValue.memoryGB, upTo: NewVM.memoryLimitGB), id: \.self) { Text(tr("%1 GB", $0)).tag($0) } }
                    ScreenPicker(size: s.display, bad: $badScreen)
                }.disabled(bound)
            }
        }
    }

    @ViewBuilder private var cleanFields: some View {
        PlacePicker(machines: machines, place: $wishes.place, source: "")
        Section {
            Picker(selection: $wishes.automatic) {
                Text(tr("I will do it myself")).tag(false)
                Text(tr("Automatic")).tag(true).selectionDisabled(info?.canBeSetUp != true)
            } label: {
                Text(tr("First setup"))
                if let info, !info.canBeSetUp { Text(tr("Automatic setup knows only macOS %1.", Recipe.systems(Speech.locale))) }
            }
            if wishes.automatic { AccessibilityToggle(on: $wishes.accessibility) }
        } footer: {
            Text(wishes.automatic
                 ? tr("ViyVM will create a user with a random password, keep it in the Keychain, and install the guest tools. That takes 10–20 minutes. It needs the text recognition of this Mac, which is tried first.")
                 : tr("When macOS is installed, press “Start Setup” at the machine: its window will open, and you will answer the questions of macOS. Then install the guest tools from the menu of the machine.")).foregroundStyle(.secondary)
        }
        Section(tr("Hardware"), isExpanded: $showHardware) { HardwareFields(hardware: $wishes.hardware); ScreenPicker(size: $wishes.hardware.display, bad: $badScreen) }
        Section(tr("More"), isExpanded: $showMore) { ModelFields(wishes: $wishes, info: info) }
        Section { LicenseFields(agreed: $wishes.license) } footer: { Text(tr("Installing takes several minutes and one of the two places for running machines. You can close the app.")).foregroundStyle(.secondary) }
    }

    private func create() {
        busy = true
        Task {
            let done = if from == .clean { await machines.build(name, wishes.machineArguments, machine: true) }
                else { await machines.create(name, from: image, options, saved: source?.savedAt != nil, settings: bound || settings == ofImage ? nil : settings) }
            if done { dismiss() }
            busy = false
        }
    }
}

/// A name for a copy or for an image of a VM.
struct NameSheet: View {
    enum Kind { case copy(String), image(String) }
    var machines: Machines
    var kind: Kind
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var options = CopyOptions()
    @State private var busy = false

    private var source: Machine? { switch kind { case .copy(let vm), .image(let vm): machines.list.first { $0.name == vm } } }
    private var saved: Bool { source?.savedAt != nil }
    private var sharing: Bool { (try? Home.current().open(.vms, source?.name ?? ""))?.meta.extras?.shares != nil }
    private var taken: [String] { if case .copy = kind { machines.list.map(\.name) } else { machines.images.map(\.name) } }
    private var problem: String? { Machine.problem(name, taken: taken) }

    var body: some View {
        Form {
            Section {
                TextField(tr("Name"), text: $name)
                if let problem, !problem.isEmpty { Text(problem).font(.callout).foregroundStyle(.red) }
            } header: {
                switch kind {
                case .copy(let vm): Text(tr("Copy of the machine “%1”", vm))
                case .image(let vm): Text(tr("Image of the machine “%1”", vm))
                }
            } footer: {
                if case .image = kind { Text(tr("The machine itself stays. Everything in it will also get into the machines made from this image.")).foregroundStyle(.secondary) }
            }
            if case .copy(let vm) = kind {
                PlacePicker(machines: machines, place: $options.place, source: vm)
                CopyOptionsView(options: $options, udid: source?.udid, savedAt: source?.savedAt, full: machines.full)
            } else if let at = source?.savedAt {
                if sharing { Text(tr("The saved state will not go into the image: images don't keep shared folders, and the state fits only with them.")).foregroundStyle(.secondary) } else { StateToggle(on: $options.state, savedAt: at) }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button(tr("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Create")) { create() }.keyboardShortcut(.defaultAction).disabled(problem != nil || options.identity == nil || busy)
            }.padding()
        }
        .frame(width: 480).fixedSize(horizontal: false, vertical: true)
        .onAppear { switch kind { case .copy(let vm), .image(let vm): name = Machine.freeName(vm, taken: taken + [vm]) } }
        .problems(machines)
    }

    private func create() {
        busy = true
        Task {
            let done = switch kind {
            case .copy(let vm): await machines.create(name, from: vm, options, saved: saved)
            case .image(let vm): await machines.makeImage(name, from: vm, state: options.state)
            }
            busy = false
            if done { dismiss() }
        }
    }
}

/// Where a new machine goes. Not shown while there is only the main folder.
struct PlacePicker: View {
    var machines: Machines
    @Binding var place: URL?
    var source: String

    var body: some View {
        if machines.places.count > 1 {
            Section {
                Picker(tr("Folder"), selection: $place) {
                    ForEach(machines.places) { p in Text(p.words).tag(p.main ? nil : p.url as URL?).selectionDisabled(!p.connected) }
                }
            } footer: { FarNote(machines: machines, source: source, place: place) }
        }
    }
}

/// How much goes to another disk, when it does.
struct FarNote: View {
    var machines: Machines
    var source: String
    var place: URL?
    var body: some View {
        if !source.isEmpty, machines.isFar(source, place), let from = try? Home.current().find(source).url {
            Text(tr("This folder is on another disk, so %1 will be copied and checked. That takes minutes.", Speech.size(Int64(Home.room(of: from))))).foregroundStyle(.secondary)
        }
    }
}

struct MoveSheet: View {
    var machines: Machines
    var name: String
    @Environment(\.dismiss) private var dismiss
    @State private var place: URL?
    @State private var busy = false

    private var others: [Place] { machines.places.filter { $0.url.path != machines.list.first { $0.id == name }?.folder } }

    var body: some View {
        Form {
            Section {
                if machines.places.count > 1 {
                    Picker(tr("To the folder"), selection: $place) { ForEach(others) { p in Text(p.words).tag(p.url as URL?).selectionDisabled(!p.connected) } }
                } else { Text(tr("There is only the main folder. Add another one, for example on an external disk.")).foregroundStyle(.secondary) }
                if !Home.isFromEnvironment { HStack { Spacer(); Button(tr("Add a Folder…")) { Task { await machines.addFolder(); if place == nil { choose() } } } } }
            } header: { Text(tr("Move the machine “%1”", name)) } footer: { if let place { FarNote(machines: machines, source: name, place: place) } }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button(tr("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Move")) { if let place { busy = true; Task { if await machines.move(name, to: place) { dismiss() }; busy = false } } }.keyboardShortcut(.defaultAction).disabled(place == nil || busy)
            }.padding()
        }
        .frame(width: 480).fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: choose)
        .problems(machines)
    }
    private func choose() { place = others.first { $0.connected }?.url }
}

struct ImagesSheet: View {
    var machines: Machines
    @Binding var sheet: Sheet?
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: ImageItem?
    @State private var discarding: BuildItem?

    var body: some View {
        List {
            ForEach(machines.builds.filter { !$0.machine }) { b in BuildRow(machines: machines, build: b, discard: { discarding = b }) }
            ForEach(machines.images) { i in row(i) }
        }
        .overlay { if machines.images.isEmpty, !machines.builds.contains(where: { !$0.machine }) { ContentUnavailableView(tr("No Images"), systemImage: "square.stack.3d.up", description: Text(tr("An image is a macOS that is ready to use, from which machines are made instantly."))) } }
        .safeAreaInset(edge: .bottom) {
            HStack { Button(tr("Build macOS Image…")) { sheet = .build }; Spacer(); Button(tr("Done")) { dismiss() }.keyboardShortcut(.defaultAction) }.padding().background(.bar)
        }
        .frame(width: 560, height: 420)
        .alert(tr("Delete the image “%1” permanently?", deleting?.name ?? ""), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { i in
            Button(tr("Delete Permanently"), role: .destructive) { Task { await machines.delete(.images, i.name) } }
            Button(tr("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { _ in Text(tr("Machines made from it will stay. This can't be undone. The password of its user stays in Passwords.")) }
        .alert(tr("Discard the build “%1”?", discarding?.name ?? ""), isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), presenting: discarding) { b in
            Button(tr("Discard"), role: .destructive) { Task { await machines.discardBuild(b.name) } }
            Button(tr("Cancel"), role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { _ in Text(tr("The unfinished image and its temporary machine will be deleted. The downloaded macOS file will stay.")) }
        .problems(machines, when: deleting == nil && discarding == nil)
    }

    private func row(_ i: ImageItem) -> some View {
            HStack {
                VStack(alignment: .leading) {
                    Text(i.name)
                    Text([i.os.map { "macOS \($0)" }, i.udid].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { deleting = i } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help(tr("Delete…")).accessibilityLabel(tr("Delete the image %1", i.name))
            }
    }
}

struct DetailsSheet: View {
    var machines: Machines
    var id: String
    @Environment(\.dismiss) private var dismiss
    @State private var status: VMStatus?
    @State private var updating = false
    @State private var disk: (taken: Int64, size: Int64, model: Int?)?

    private var machine: Machine? { machines.list.first { $0.id == id } }
    private var name: String { machine?.name ?? id }

    var body: some View {
        Form {
            if let e = machine?.error {
                Section(tr("What Happened")) {
                    Text(e.message).textSelection(.enabled).font(.callout.monospaced()).lineLimit(12)
                    if let hint = e.hint { Text(hint).textSelection(.enabled).foregroundStyle(.secondary) }
                    HStack {
                        Button(tr("Copy")) { copy(e.description) }
                        if machine?.trouble == nil { Button(tr("Start Again")) { Task { await machines.start(name) }; dismiss() }.disabled(machines.full) }
                        if machine?.trouble == nil, machine?.savedAt != nil {
                            Button(tr("Start Without the Saved State")) { Task { await machines.start(name, fresh: true) }; dismiss() }.disabled(machines.full)
                                .help(tr("The saved state will be deleted, and macOS will start as after a power cut"))
                        }
                    }
                }
            }
            Section(name) {
                LabeledContent(tr("Status"), value: machine?.stateText ?? tr("None"))
                if let at = machine?.savedAt { LabeledContent(tr("State saved"), value: Speech.date(at)) }
                LabeledContent("macOS", value: machine?.os ?? tr("Known after the first start"))
                LabeledContent(tr("Created from"), value: machine?.origin ?? "—")
                if let disk { LabeledContent(tr("Disk"), value: tr("Takes %1, can grow to %2", Speech.size(disk.taken), Speech.size(disk.size))) }
                if let model = disk?.model { LabeledContent(tr("Hardware model"), value: "v\(model)") }
                if let folder = machine?.folder { LabeledContent(tr("Folder"), value: machines.places.first { $0.url.path == folder }?.words ?? folder) }
                if machine?.trouble == nil { LabeledContent("Provisioning UDID") {
                    if let udid = machine?.udid {
                        HStack { Text(udid).monospaced().textSelection(.enabled); Button(tr("Copy UDID"), systemImage: "doc.on.doc") { copy(udid) }.labelStyle(.iconOnly).buttonStyle(.borderless) }
                    } else { Text(tr("Visible only in the machine itself: the hardware model is new")).foregroundStyle(.secondary) }
                } }
                if let text = machine?.network.map({ $0.words ?? tr("Under control, no changes") }) { LabeledContent(tr("Network"), value: text) }
                if machine?.trouble == nil { LabeledContent("Accessibility", value: status?.accessibility.map { $0 ? tr("Allowed") : tr("Not allowed") } ?? tr("Visible when the machine is ready")) }
            }
            if machine?.trouble == nil { Section("Guest tools") {
                if machine?.state == .guestReady {
                    LabeledContent(tr("Version"), value: status?.guest["session"]?.version ?? "—")
                    HStack {
                        Button(tr("Update")) { updating = true; Task { _ = await machines.updateTools(name); status = await machines.details(name); updating = false } }.disabled(updating)
                        if updating { ProgressView().controlSize(.small) }
                    }
                } else if machine?.isStill == true {
                    Text(tr("If the machine does not have them yet: start it with the disk, open the ViyVM Guest Tools volume in it, and in Terminal run sudo with the file install.sh from this volume.")).foregroundStyle(.secondary)
                    Button(tr("Start with the Guest Tools Disk")) { Task { await machines.start(name, tools: true) }; dismiss() }.disabled(machines.full || machine?.savedAt != nil)
                } else { Text(tr("No answer yet")).foregroundStyle(.secondary) }
            } }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) { HStack { Spacer(); Button(tr("Done")) { dismiss() }.keyboardShortcut(.defaultAction) }.padding().background(.bar) }
        .frame(width: 560, height: machine?.error == nil ? 430 : 560)
        .task {
            guard machine?.trouble == nil, let name = machine?.name else { return }
            let home = Home.current()
            disk = try? await blocking { let b = try home.open(.vms, name); return (b.diskTaken, b.diskSize, MachineIdentity.modelVersion(b.config.hardwareModel)) }
        }
        .task(id: machine?.state) { status = machine?.state == .guestReady ? await machines.details(name) : nil }
        .problems(machines)
    }
}

@MainActor func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
