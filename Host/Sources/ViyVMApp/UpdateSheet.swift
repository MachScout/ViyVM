import SwiftUI
import ViyCore
import ViyProtocol

extension Machines {
    /// Asks the runner for something about updates, as the person at the Mac.
    func update<T: Decodable & Sendable>(_ name: String, _ method: String, _ params: some Encodable, timeout: Double) async throws -> T {
        try await Self.request(name, method, JSONValue(encoding: params), timeout: timeout).decode()
    }
}

/// macOS Updates of one machine: its version, betas on or off, what Apple offers, and how far an installation is.
struct UpdateSheet: View {
    var machines: Machines
    var name: String
    @Environment(\.dismiss) private var dismiss
    @State private var status: UpdateStatus?
    @State private var progress: UpdateProgress?
    /// Apple is being asked, or the channel is being changed.
    @State private var asking = false
    /// From the press on Install until the runner has begun or refused.
    @State private var beginning = false
    @State private var agreed = false
    @State private var chosen: String?
    @State private var problem: String?
    /// Made-up content, for drawing in tests, asks no VM: the user may have one with that name.
    private let live: Bool

    init(machines: Machines, name: String, status: UpdateStatus? = nil) { live = status == nil; self.machines = machines; self.name = name; _status = State(initialValue: status); _progress = State(initialValue: status?.progress) }

    private var goesOn: Bool { progress?.phase.ended == false }
    /// The newest of each major version: that is what gets installed.
    private var offers: [MacOffer] { Self.offers(status) }
    static func offers(_ s: UpdateStatus?) -> [MacOffer] { (s?.offers ?? []).reduce(into: []) { out, o in if !out.contains(where: { $0.major == o.major }) { out.append(o) } } }
    private var offer: MacOffer? { offers.first { $0.label == chosen } ?? offers.first { $0.major == (status?.channel.macos ?? status?.now.major) } ?? offers.first }

    var body: some View {
        Form {
            if let status {
                Section {
                    LabeledContent(tr("Installed")) { Text(status.now.version + (status.now.build.map { " (\($0))" } ?? "")).textSelection(.enabled) }
                    if !goesOn { betas(status) }
                }
                if goesOn || progress?.phase.ended == true { Section(tr("Installation")) { installation } }
                if !goesOn { offered(status) }
            } else if let problem { Label(problem, systemImage: "exclamationmark.triangle") } else { ProgressView().frame(maxWidth: .infinity) }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top) { Text(tr("macOS in “%1”", name)).font(.headline).frame(maxWidth: .infinity).padding(.top, 12) }
        .safeAreaInset(edge: .bottom) {
            HStack {
                if asking || beginning { ProgressView().controlSize(.small); Text(beginning ? tr("Checking whether it can be installed…") : tr("Asking Apple. This may take some minutes.")).foregroundStyle(.secondary) }
                Spacer()
                Button(tr("Close"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if !goesOn, let offer { Button(tr("Install %1", offer.version)) { install(offer) }.keyboardShortcut(.defaultAction).disabled(!agreed || asking || beginning) }
            }.padding().background(.bar)
        }
        .frame(width: 520, height: 560)
        .task { if live, status == nil { await load() } }
        .task(id: goesOn) { if live { await follow() } }
    }

    // MARK: Parts

    @ViewBuilder private func betas(_ s: UpdateStatus) -> some View {
        let known = BetaChannel.all.map(\.macos).filter { $0 >= s.now.major ?? 0 }
        Toggle(isOn: Binding(get: { s.channel.kind != .release }, set: { change($0 ? .init(channel: .beta, macos: known.contains(s.now.major ?? 0) ? nil : known.first) : .init(channel: .release)) })) {
            Text(tr("Developer betas"))
            Text(tr("No Apple Account is needed. When they are switched off, a beta that is installed stays. macOS switches them off itself after each update."))
        }.disabled(asking || beginning || known.isEmpty && s.channel.kind == .release)
        if s.channel.kind == .own { Text(tr("The channel was set by hand.")).foregroundStyle(.secondary) } else if s.channel.kind == .beta, known.count > 1 {
            Picker(tr("Betas of"), selection: Binding(get: { s.channel.macos ?? 0 }, set: { change(.init(channel: .beta, macos: $0)) })) { ForEach(known, id: \.self) { Text(verbatim: "macOS \($0)").tag($0) } }.disabled(asking || beginning)
        }
    }

    @ViewBuilder private func offered(_ s: UpdateStatus) -> some View {
        Section {
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
            if s.offers == nil {
                if !asking { Text(tr("What Apple offers is not known: %1", s.unknown ?? "")) }
            } else if offers.isEmpty { Text(s.channel.kind == .release ? tr("Apple offers nothing newer.") : tr("Apple offers no beta now.")) } else {
                if s.channel.kind != .release, !offers.contains(where: \.beta) { Text(tr("Apple offers no beta now.")) }
                Picker(selection: Binding(get: { offer?.label }, set: { chosen = $0 })) {
                    ForEach(offers, id: \.label) { o in Text(verbatim: o.title + (o.build.map { " (\($0))" } ?? "") + (o.size.map { ", " + Speech.size($0) } ?? "")).tag(String?.some(o.label)) }
                } label: { EmptyView() }.pickerStyle(.radioGroup).labelsHidden()
            }
        } header: {
            HStack { Text(tr("Offered by Apple")); Spacer(); Button(tr("Ask Again")) { Task { await ask() } }.disabled(asking || beginning).controlSize(.small) }
        }
        if !offers.isEmpty {
            Section {
                LicenseFields(agreed: $agreed)
                Text(tr("The installation takes from half an hour to some hours, and there is no way back. To keep the machine as it is now, stop it and duplicate it first.")).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var installation: some View {
        if let p = progress {
            LabeledContent(p.offer.title) { Text(Self.words(p.phase)) }
            if !p.phase.ended {
                if let n = p.percent { ProgressView(value: Double(n), total: 100) } else { ProgressView().progressViewStyle(.linear) }
                if let note = p.note { Text(note).foregroundStyle(.secondary) }
                if p.still != nil { Text(tr("macOS checks its files now. The bar may stand still for an hour.")).foregroundStyle(.secondary) }
                Text(p.phase.isDelicate ? tr("Don't switch the machine off now: macOS in it could break.") : tr("The machine is being used for this: input from others is refused meanwhile. This window may be closed.")).foregroundStyle(.secondary)
            }
            if p.phase.ended, let note = p.note { Text(note).foregroundStyle(.secondary) }
            if p.phase == .done, p.accessibility == false { Label(tr("The guest tools have lost their Accessibility access."), systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if let e = p.error { Text([e.message, e.hint].compactMap { $0 }.joined(separator: "\n")).textSelection(.enabled) }
        }
    }

    static func words(_ p: UpdateProgress.Phase) -> String {
        switch p {
        case .settings: tr("Going through System Settings…")
        case .downloading: tr("Downloading and preparing…")
        case .preparing: tr("Getting ready to restart…")
        case .restarting: tr("Restarting. This takes 3 to 40 minutes.")
        case .starting: tr("Waiting for the desktop…")
        case .done: tr("Installed.")
        case .failed: tr("Failed.")
        }
    }

    // MARK: Doing

    private func attempt(_ job: () async throws -> Void) async {
        problem = nil
        do { try await job() } catch {
            let e = error as? ViyError
            problem = [e?.message ?? error.localizedDescription, e?.hint].compactMap { $0 }.joined(separator: "\n")
        }
    }
    private func take(_ s: UpdateStatus) { status = s; if let p = s.progress { progress = p } }

    /// First what is known at once, then what Apple says.
    private func load() async {
        await attempt { take(try await machines.update(name, "vm.update_status", UpdateStatusRequest(ask: false), timeout: 40)) }
        if status != nil, !goesOn { await ask() }
    }
    private func ask() async {
        asking = true; defer { asking = false }
        await attempt { take(try await machines.update(name, "vm.update_status", UpdateStatusRequest(), timeout: UpdateStatusRequest.patience)) }
    }
    private func change(_ r: UpdateChannelRequest) {
        asking = true
        Task {
            defer { asking = false }
            await attempt { take(try await machines.update(name, "vm.update_channel", r, timeout: UpdateChannelRequest.patience)) }
            // The switch has to show what is so, also after a failure half-way.
            if problem != nil, let s: UpdateStatus = try? await machines.update(name, "vm.update_status", UpdateStatusRequest(ask: false), timeout: 40) { take(s) }
        }
    }
    private func install(_ o: MacOffer) {
        beginning = true
        Task {
            defer { beginning = false }
            await attempt { progress = try await machines.update(name, "vm.update_install", UpdateInstallRequest(macos: o.major, acceptLicense: agreed), timeout: UpdateInstallRequest.patience) }
        }
    }
    private func follow() async {
        while goesOn, !Task.isCancelled, let p = progress {
            do {
                progress = try await machines.update(name, "vm.update_progress", UpdateProgressRequest(since: p.change, seconds: 20), timeout: 40)
            } catch {
                guard !Task.isCancelled else { return }
                if machines.list.first(where: { $0.id == name })?.runs != true {
                    progress?.phase = .failed; progress?.error = ViyError(.updateFailed, tr("The machine was switched off during the update. Start it and look at its version here."))
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        // The version at the top is the old one until it is asked for again.
        if let to = progress?.to { status?.now = to; status?.offers = nil; status?.unknown = nil; await ask() }
    }
}
