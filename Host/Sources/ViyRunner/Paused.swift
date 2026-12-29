import ViyProtocol

/// A VM that stands still in the memory of this Mac. macOS there answers nothing, and what is sent to it would wait and then come all at once.
/// So whatever needs it is refused at once, instead of running into a time limit.
enum Paused {
    /// What this Mac can do alone. The picture is the last one.
    static let answers: Set = ["vm.state", "vm.events", "vm.screenshot", "vm.show", "vm.hide", "vm.show_events", "vm.record_stop", "vm.journal", "vm.update_progress",
                               "vm.net", "vm.net_log", "vm.net_set", "vm.net_capture_start", "vm.net_capture_stop", "vm.stop", "vm.pause", "vm.resume", HostFileRequest.method]

    static let refusal = ViyError(.vmPaused, "This VM is paused, so nothing was done.", hint: "Let it go on: viy resume <vm>, or vm_pause with action resume. Its state and the last picture can be seen meanwhile.")

    static let interruption = ViyError(.vmPaused, "The VM was paused before this was done.", hint: "Nobody knows how far it came. Let it go on with viy resume <vm>, and look.")

    /// `ActionQueue` and `GuestConnection` refuse once more, right before something is done.
    static func refuse(_ method: String, _ state: VMState) throws {
        guard state == .paused, !answers.contains(method), !method.hasPrefix("debug.") else { return }
        throw refusal
    }
}
