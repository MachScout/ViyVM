import ViyProtocol

/// An answer that the guest remembers would hide new network rules, and the next question would not come at all. A paused guest can't forget
/// them, so it does when it goes on.
@MainActor final class OldNames {
    private let guest: GuestHub
    private var due = false
    init(_ guest: GuestHub) { self.guest = guest }

    func rulesChanged() async { due = true; await forget() }

    func forget() async {
        guard due, guest.parts[.root] != nil else { return }
        due = false
        do { _ = try await guest.call(.root, "net.forget_names", timeout: 6) } catch let e as ViyError where e.code == .vmPaused { due = true } catch { log("the guest did not forget its DNS answers: \(error)") }
    }
}
