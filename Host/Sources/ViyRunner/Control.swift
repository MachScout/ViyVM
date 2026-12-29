import Foundation
import ViyProtocol

/// Who may act in the VM. While a person has control, everybody else is refused; watching is always allowed.
struct Control {
    typealias Instant = ContinuousClock.Instant
    /// Nobody is hurried until an agent was refused. Then a person who does nothing for this long is asked, and then control goes back.
    static let patience = 120.0, countdown = 30.0

    enum Phase: Equatable {
        case watching, controlling, waiting
        /// Seconds until control goes back by itself.
        case returning(Int)
        case over
    }

    private(set) var held = false
    /// Tells one time of control from the next.
    private(set) var period = 0
    private var refused: Instant?
    private var acted = Instant.now

    mutating func take(at now: Instant = .now) { if !held { period += 1 }; held = true; refused = nil; acted = now }
    mutating func release() { held = false; refused = nil }
    mutating func personActed(at now: Instant = .now) { acted = now }
    /// Whether the person who chose something in this period is still the one in control.
    func holds(since period: Int) -> Bool { held && self.period == period }
    /// Only the first refusal starts the clock.
    mutating func refuse(at now: Instant = .now) { if held, refused == nil { refused = now } }

    func phase(at now: Instant = .now) -> Phase {
        guard held else { return .watching }
        guard let refused else { return .controlling }
        let idle = max(refused, acted).duration(to: now) / .seconds(1)
        if idle < Self.patience { return .waiting }
        let left = Self.patience + Self.countdown - idle
        return left > 0 ? .returning(Int(left.rounded(.up))) : .over
    }

    /// Requests that change something in the VM. Stopping by force is the way out when nobody is at the window.
    static func acts(_ r: Request) -> Bool {
        switch r.method {
        case "vm.input", "vm.element_action", "vm.type_credential", "vm.update_tools", "vm.apply_settings", "vm.request_accessibility", "vm.net_set", "vm.permission": true
        case "vm.exec", "vm.exec_start", "vm.exec_secret", "vm.exec_root", "vm.pause", "vm.resume": true
        case "vm.exec_look": r.params["stop"]?.bool == true
        case "vm.copy": r.params["direction"]?.string != CopyRequest.Direction.fromVM.rawValue
        case "vm.stop": r.params["force"]?.bool != true
        default: Methods.file(r.method)?.acts[r.method] ?? false
        }
    }

    /// Set while something runs for the person at the window or for the runner itself, not for a client.
    @TaskLocal static var trusted = false

    static var refusal: ViyError {
        ViyError(.personInControl, "A person controls this VM now, so nothing was done.",
                 hint: "Looking is allowed. Wait for the event control.released, look at the screen again, then go on.")
    }
}
