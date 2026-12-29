import SwiftUI
import ViyCore

/// What can be chosen for a copy, the same as the options of `viy clone`.
struct CopyOptions: Equatable {
    enum ECID: Hashable { case automatic, keep, new, own }
    var ecid = ECID.automatic
    var typed = ""
    /// Take the saved state along, when there is one.
    var state = true
    var fullCopy = false
    var start = false
    /// Nil for the main folder.
    var place: URL?

    /// Nil while the typed ECID can't be used.
    var identity: IdentityChoice? {
        switch ecid {
        case .automatic: .automatic
        case .keep: .keep
        case .new: .new
        case .own: (try? MachineIdentity.parseECID(typed.trimmingCharacters(in: .whitespaces))).map { .ecid($0) }
        }
    }
    /// With the saved state the copy has to keep the ECID.
    func identity(saved: Bool) -> IdentityChoice? { saved && state ? .automatic : identity }
}

extension Machines {
    func create(_ name: String, from source: String, _ o: CopyOptions, saved: Bool, settings: VMSettings? = nil) async -> Bool {
        guard let identity = o.identity(saved: saved) else { return false }
        return await create(name, from: source, identity: identity, fullCopy: o.fullCopy, state: o.state, start: o.start && !full, in: o.place, settings: settings)
    }
}

struct CopyOptionsView: View {
    @Binding var options: CopyOptions
    /// Known only for the old hardware model.
    var udid: String?
    var savedAt: Date?
    var full: Bool
    /// An image never runs itself, so there is no original to run beside.
    var fromImage = false

    private var bound: Bool { savedAt != nil && options.state }

    var body: some View {
        Section {
            if let savedAt { StateToggle(on: $options.state, savedAt: savedAt) }
            Picker("ECID", selection: bound ? .constant(.keep) : $options.ecid) {
                Text(udid == nil ? tr("Automatic: new") : tr("Automatic: same as the original")).tag(CopyOptions.ECID.automatic)
                Text(tr("Same as the original")).tag(CopyOptions.ECID.keep)
                Text(tr("New")).tag(CopyOptions.ECID.new)
                Text(tr("Enter…")).tag(CopyOptions.ECID.own)
            }
            .disabled(bound)
            if !bound, options.ecid == .own {
                TextField(tr("Value"), text: $options.typed, prompt: Text("0x1122334455667788"))
                if !options.typed.isEmpty, options.identity == nil { Text(tr("A 64-bit number, for example 0x1122334455667788.")).font(.callout).foregroundStyle(.red) }
            }
            Toggle(isOn: $options.fullCopy) { Text(tr("Full copy of the disk")); Text(tr("Needed only where the disk can't make instant copies (not APFS). Takes much more space and time.")) }
            Toggle(tr("Start after creating"), isOn: Binding(get: { options.start && !full }, set: { options.start = $0 })).disabled(full)
            if full { Text(tr("Two machines are running already, and macOS allows no more.")).font(.callout).foregroundStyle(.secondary) }
        } footer: { Text(note).foregroundStyle(.secondary) }
    }

    private var note: String {
        if fromImage, !bound, options.ecid == .automatic || options.ecid == .keep, udid != nil {
            return tr("The provisioning UDID will be the same as in the image. Two machines with it can run together.")
        }
        if fromImage, bound { return tr("The saved state fits only the ECID of the image. Two machines with this state can't run at the same time.") }
        if bound { return tr("The saved state fits only the same ECID, so the copy will have it too.") }
        switch options.ecid {
        case .automatic where udid == nil, .new: return tr("The provisioning UDID of the copy will be different: add it to your profile for signing.")
        case .automatic: return tr("The provisioning UDID stays the same, and the copy can run together with the original.")
        case .keep where udid == nil: return tr("The provisioning UDID stays the same, but the copy and the original can't run at the same time.")
        case .keep: return tr("The provisioning UDID stays the same, and the copy can run together with the original.")
        case .own:
            guard udid != nil, case .ecid(let e)? = options.identity else { return tr("The provisioning UDID depends on the ECID.") }
            return tr("The provisioning UDID will be %1.", MachineIdentity.udid(model: MachineIdentity.v1Model(), identifier: MachineIdentity.identifier(ecid: e)) ?? tr("different"))
        }
    }
}

struct StateToggle: View {
    @Binding var on: Bool
    var savedAt: Date
    var body: some View {
        Toggle(isOn: $on) {
            Text(tr("With the saved state"))
            Text(on ? tr("Goes on from the moment it was saved, %1. It can't run at the same time as the original.", Speech.date(savedAt))
                    : tr("macOS will start as after a power cut: what was open and not saved does not get into the copy."))
        }
    }
}
