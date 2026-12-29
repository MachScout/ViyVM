import Darwin
import Foundation
import LocalAuthentication
import Synchronization
import ViyProtocol

/// The person at the Mac agrees with Touch ID or the password of the Mac before a value is shown.
/// It guards against showing by accident. An agent that rules a VM can still type a password into a field of its own there.
public enum Approval {
    public static func ask(_ account: String) throws { try confirm(tr("show the values of the account “%1”. Asked by: %2", account, asker), refused) }

    /// Before the command line gives agents more freedom: an agent can run it too.
    public static func loosen(_ vm: String?) throws {
        try confirm(vm.map { tr("allow agents more in the machine “%1”. Asked by: %2", $0, asker) } ?? tr("allow agents more in new machines. Asked by: %1", asker), ViyError(.userRefused, "Not confirmed, so the rules stay as they are."))
    }

    /// Before the values of an account can go where they could not go before.
    public static func loosen(account: String) throws {
        try confirm(tr("let the account “%1” go where it may not go now. Asked by: %2", account, asker), ViyError(.userRefused, "Not confirmed, so the account stays as it is."))
    }

    /// Before an account is typed whose owner wants to be asked each time. Whoever waits for it is not kept for ever.
    public static func typing(_ account: String, vm: String, _ place: AccountPlace) throws {
        let there = [place.app?.name, place.page].compactMap { $0 }.map { Question.visible($0, limit: 80) }.joined(separator: ", ")
        try confirm(tr("type the account “%1” in the machine “%2” into: %3", account, vm, there.isEmpty ? "?" : there), ViyError(.userRefused, "The user has to confirm each time that this account is typed, and did not. Nothing was typed."), patience: 100)
    }

    private static func confirm(_ reason: String, _ refused: ViyError, patience: Double? = nil) throws {
        #if DEBUG
        // Only together with the test accounts, so it never opens the real ones.
        let env = ProcessInfo.processInfo.environment
        if env["VIY_TEST_CREDENTIALS"] != nil, let answer = env["VIY_TEST_APPROVAL"] { if answer == "yes" { return }; throw refused }
        #endif
        let context = LAContext(), done = DispatchSemaphore(value: 0), answer = Mutex<Bool?>(nil), box = Box(answer)
        var why: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &why) else {
            throw ViyError(.keychainUnavailable, "This Mac can't ask you to confirm: \(why?.localizedDescription ?? "no reason given")")
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in box.answer.withLock { $0 = ok }; done.signal() }
        if let patience { if done.wait(timeout: .now() + patience) != .success { context.invalidate(); throw refused } } else { done.wait() }
        guard box.answer.withLock({ $0 }) == true else { throw refused }
    }

    static let refused = ViyError(.userRefused, "Not confirmed, so nothing is shown.")

    /// The program that started this one, for example ViyVM, zsh or claude.
    private static var asker: String {
        var name = [CChar](repeating: 0, count: 256)
        return proc_name(getppid(), &name, UInt32(name.count)) > 0 ? String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : "?"
    }
    private final class Box: Sendable { let answer: Mutex<Bool?>; init(_ a: consuming Mutex<Bool?>) { answer = a } }
}
