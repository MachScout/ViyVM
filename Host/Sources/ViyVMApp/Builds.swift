import SwiftUI
import UniformTypeIdentifiers
import ViyImageBuilder
import ViyCore
import ViyProtocol

/// A build of an image, going on or stopped half-way.
struct BuildItem: Identifiable, Equatable, Sendable {
    var name: String
    var stage: BuildStage?
    var number = 1, count = 5
    var progress: Double?
    var note: String?
    var error: ViyError?
    var runs = false
    /// It becomes a VM, which is in the list of machines from the beginning.
    var machine = false
    var folder: String?
    var id: String { name }
    var takesPlace: Bool { runs && stage != nil && stage != .ipsw }

    init(name: String, stage: BuildStage?, progress: Double? = nil, error: ViyError? = nil, runs: Bool) { self.name = name; self.stage = stage; self.progress = progress; self.error = error; self.runs = runs }
    init(_ b: (name: String, record: BuildRecord, runs: Bool)) {
        self.init(name: b.name, stage: b.record.stage, progress: b.runs ? b.record.progress : nil, error: b.runs ? nil : b.record.error, runs: b.runs)
        machine = b.record.options.machine != nil; folder = b.record.options.machine?.folder?.path
        note = b.record.note; count = b.record.stages.count
        number = (b.record.stage.flatMap { b.record.stages.firstIndex(of: $0) } ?? 0) + 1
    }

    var text: String {
        let what = switch stage {
        case .ipsw: tr("macOS file from Apple")
        case .install: tr("installing macOS")
        case .firstStart: tr("first start and the user")
        case .tools: tr("guest tools and settings")
        case .accessibility: tr("Accessibility access")
        case .check: tr("check")
        case nil: tr("beginning")
        }
        return tr("%1, step %2 of %3", what, number, count) + (progress.map { ", \(Int($0 * 100))%" } ?? "")
    }
}

extension BuildItem {
    /// For the row of a machine, where there is little room.
    var short: String {
        guard runs else { return tr("Not finished") }
        let what = switch stage {
        case .ipsw, nil: tr("Getting macOS")
        case .install: tr("Installing macOS")
        default: tr("Setting macOS up")
        }
        return what + (progress.map { ", \(Int($0 * 100))%" } ?? "…")
    }
}

struct BuildRow: View {
    var machines: Machines
    var build: BuildItem
    var discard: () -> Void

    /// Its machine was left running, so it already has one of the two places.
    private var ownRuns: Bool { machines.list.contains { $0.name == Builder.vmName(build.name) && $0.runs } }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(build.name)
                Text(build.runs ? build.text : tr("Stopped: %1", build.text)).font(.caption).foregroundStyle(.secondary)
                if build.runs { ProgressView(value: build.progress).controlSize(.small) }
                if let e = build.error { Text(e.message).font(.caption).foregroundStyle(.red).lineLimit(4).textSelection(.enabled) }
            }
            Spacer()
            if build.runs { Button(tr("Stop")) { Task { await machines.stopBuild(build.name) } }.help(tr("You can continue later from the last finished step")) } else {
                Button(tr("Continue")) { Task { _ = await machines.build(build.name, ["--continue"]) } }.disabled(machines.full && !ownRuns)
                Button(tr("Discard…"), action: discard)
            }
        }
        .controlSize(.small)
    }
}

/// What the person chose, and the words of `viy image build` or `viy create` for it.
struct BuildWishes: Equatable {
    enum Source: Hashable { case release(String), latest, file(URL) }
    enum Identity: Hashable { case new, ecid }
    var source: Source = .release(Release.all.last?.version ?? "")
    var model = ModelChoice.auto
    var identity = Identity.new, ecid = ""
    var hardware = NewVM()
    var accessibility = false, license = false
    /// Only for a machine.
    var automatic = false, place: URL?

    var ecidIsBad: Bool { identity == .ecid && (try? MachineIdentity.parseECID(ecid)) == nil }

    var arguments: [String] {
        var a = ["--ipsw"]
        switch source { case .release(let v): a.append(v); case .latest: a.append("latest"); case .file(let u): a.append(u.path) }
        if model != .auto { a += ["--model", model.rawValue] }
        if identity == .ecid { a += ["--ecid", ecid] }
        a += ["--cpus", "\(hardware.cpus)", "--memory", "\(hardware.memoryGB)", "--disk", "\(hardware.diskGB)"]
        if accessibility { a.append("--accessibility") }
        if license { a.append("--accept-license") }
        return a
    }
    var machineArguments: [String] {
        var w = self
        if !automatic { w.accessibility = false }
        return w.arguments + ["--display", "\(hardware.display)"] + (automatic ? ["--auto"] : []) + (place.map { ["--folder", $0.path] } ?? [])
    }
}

/// What is known of the chosen macOS before it is installed.
struct MacInfo: Equatable, Sendable {
    var version, build: String
    /// The hardware model it asks for.
    var model: Int?
    /// To be downloaded; nil when the file is here.
    var size: Int64?
    var host: String?
    var major: Int { Int(version.prefix { $0 != "." }) ?? 0 }
    var canBeSetUp: Bool { Builder.canSetUp(major) }
    var suggestedName: String { "macos-\(version)" }

    init(version: String, build: String, model: Int?, size: Int64? = nil, host: String? = nil) { self.version = version; self.build = build; self.model = model; self.size = size; self.host = host }
    init(_ r: Release, _ home: Home) { self.init(version: r.version, build: r.build, model: r.model, size: r.local(home) == nil ? r.size : nil, host: r.url.host()) }
    init(_ i: RestoreImage) { self.init(version: i.version, build: i.build, model: i.modelVersion) }

    /// May ask Apple or read a file, so not on the main thread.
    static func of(_ s: BuildWishes.Source, _ home: Home) throws -> MacInfo {
        switch s {
        case .release(let v): MacInfo(try Release.find(v), home)
        case .latest: MacInfo(try Release.latest(), home)
        case .file(let u): MacInfo(try RestoreImage(u))
        }
    }
}

/// Which macOS.
struct MacPicker: View {
    @Binding var wishes: BuildWishes
    @Binding var info: MacInfo?
    @State private var choosing = false
    @State private var failure: String?

    var body: some View {
        Picker("macOS", selection: $wishes.source) {
            ForEach(Release.all, id: \.version) { r in Text(verbatim: "macOS \(r.version) (\(r.build))").tag(BuildWishes.Source.release(r.version)) }
            Text(tr("Latest from Apple")).tag(BuildWishes.Source.latest)
            if case .file(let u) = wishes.source { Text(u.lastPathComponent).tag(wishes.source) }
        }
        .task(id: wishes.source) { await look() }
        LabeledContent { Button(tr("Choose .ipsw File…")) { choosing = true } } label: {
            if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) } else { Text(words).foregroundStyle(.secondary) }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [UTType(filenameExtension: "ipsw") ?? .data]) { r in if case .success(let u) = r { wishes.source = .file(u) } }
    }

    private var words: String {
        guard let info else { return wishes.source == .latest ? tr("Asking Apple…") : tr("Reading…") }
        let what = wishes.source == .latest ? "macOS \(info.version) (\(info.build)). " : ""
        if case .file = wishes.source { return "macOS \(info.version) (\(info.build))" }
        return what + (info.size.map { tr("%1 will be downloaded from %2", Speech.size($0), info.host ?? "") } ?? tr("The file is on the disk already"))
    }

    private func look() async {
        let source = wishes.source, home = Home.current()
        // The known ones are there at once.
        if case .release = source { failure = nil; set(try? MacInfo.of(source, home)); return }
        info = nil; failure = nil
        do {
            let found = try await blocking { try MacInfo.of(source, home) }
            if !Task.isCancelled { set(found) }
        } catch { if !Task.isCancelled { failure = (error as? ViyError)?.message ?? error.localizedDescription } }
    }
    private func set(_ i: MacInfo?) {
        if info != i { info = i }
        // What this macOS can't have is not kept as chosen.
        if i?.model == 1, wishes.model == .v2 { wishes.model = .auto }
        if let i, !i.canBeSetUp { wishes.automatic = false }
    }
}

struct ModelFields: View {
    @Binding var wishes: BuildWishes
    var info: MacInfo?
    /// 1 or 2, when it is known.
    private var model: Int? { switch wishes.model { case .v1: 1; case .v2: 2; case .auto: info?.model } }

    var body: some View {
        Picker(selection: $wishes.model) {
            Text(info?.model.map { tr("Automatic (%1)", "v\($0)") } ?? tr("Automatic")).tag(ModelChoice.auto)
            Text(verbatim: "v1").tag(ModelChoice.v1)
            Text(verbatim: "v2").tag(ModelChoice.v2).selectionDisabled(info?.model == 1)
        } label: {
            Text(tr("Hardware model"))
            if info?.model == 1 { Text(tr("This version of macOS needs v1.")) } else if wishes.model == .v1 { Text(tr("The provisioning UDID is known beforehand and can be chosen.")) }
        }
        Picker(selection: $wishes.identity) {
            Text(tr("New")).tag(BuildWishes.Identity.new)
            Text(tr("My own")).tag(BuildWishes.Identity.ecid)
        } label: { Text(verbatim: "ECID"); if model == 2 { Text(tr("Can be chosen only for the model v1.")) } }
        .disabled(model != 1)
        .onChange(of: model) { if model != 1 { wishes.identity = .new } }
        if wishes.identity == .ecid {
            TextField(tr("Value"), text: $wishes.ecid, prompt: Text(verbatim: "0x1122334455667788")).monospaced()
            if let e = try? MachineIdentity.parseECID(wishes.ecid) { LabeledContent(tr("The provisioning UDID will be"), value: String(format: "0000FE00-%016llX", e)) }
        }
    }
}

struct AccessibilityToggle: View {
    @Binding var on: Bool
    var body: some View {
        Toggle(isOn: $on) {
            Text(tr("Allow Accessibility for guest tools"))
            Text(tr("The agent will see the elements of windows. On macOS 27 this opens the whole system to guest tools, so use it only for test machines."))
        }
    }
}

struct LicenseFields: View {
    @Binding var agreed: Bool
    var body: some View {
        Toggle(tr("I have read and agree to Apple's license for this macOS"), isOn: $agreed)
        Link(tr("Licence text"), destination: URL(string: "https://www.apple.com/legal/sla/")!)
    }
}

struct BuildSheet: View {
    var machines: Machines
    @Binding var sheet: Sheet?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var wishes = BuildWishes()
    @State private var info: MacInfo?
    @State private var busy = false

    private var taken: [String] { machines.images.map(\.name) + machines.builds.map(\.name) }
    private var problem: String? { Machine.problem(name, taken: taken) }

    var body: some View {
        Form {
            Section {
                MacPicker(wishes: $wishes, info: $info)
                if let info, !info.canBeSetUp { Text(tr("ViyVM can set up only macOS %1 by itself. Create a machine from this one, set it up, and make an image of it.", Recipe.systems(Speech.locale))).font(.callout).foregroundStyle(.orange) }
                TextField(tr("Image name"), text: $name)
                if let problem, !problem.isEmpty { Text(problem).font(.callout).foregroundStyle(.red) }
            }
            Section {
                ModelFields(wishes: $wishes, info: info)
                HardwareFields(hardware: $wishes.hardware)
                AccessibilityToggle(on: $wishes.accessibility)
            }
            Section { LicenseFields(agreed: $wishes.license) } footer: {
                Text(tr("A build takes 10–20 minutes without you, and takes one of the two places for running machines. A user with a random password will be created and kept in the Keychain. You can close the app.")).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button(tr("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Build")) { build() }.keyboardShortcut(.defaultAction).disabled(problem != nil || !wishes.license || wishes.ecidIsBad || info?.canBeSetUp != true || machines.full || busy)
                    .help(machines.full ? tr("Two machines are running already, and macOS allows no more. Stop one first.") : "")
            }.padding().background(.bar)
        }
        .frame(width: 520, height: 640)
        .onAppear { wishes.hardware = (Preferences.read().newVM ?? NewVM()).fitted }
        .onChange(of: info) { name = Machine.freeName(info?.suggestedName ?? "macos", taken: taken) }
        .problems(machines)
    }

    private func build() {
        busy = true
        Task { if await machines.build(name, wishes.arguments) { sheet = .images }; busy = false }
    }
}
