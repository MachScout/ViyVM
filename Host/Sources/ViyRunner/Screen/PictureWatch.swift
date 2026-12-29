import ViyProtocol

/// Tells when the picture of the screen stands still while macOS in the VM goes on, so that a screenshot shows the past.
///
/// That nothing new comes says little by itself: on the desktop the clock gives a new picture each second, but an application in full
/// screen may give none for minutes. So the guest tools are asked to draw something that nobody sees, and its picture has to arrive.
/// What was measured: docs/results/frozen-picture.md.
struct PictureWatch {
    /// A new picture lies in another surface, or in the same one with another seed.
    struct Mark: Equatable { var surface, seed: UInt32 }
    /// It has drawn; it has not, because nobody could see it; it does not answer, although the link holds; or it can't be asked.
    enum Answer: Equatable { case drawn, unseen, silent, unknown }
    enum Step: Equatable { case none, ask, stopped(silent: Bool), movesAgain(after: Double) }

    /// Seconds without a new picture before the guest is asked, and between two questions.
    static let quiet = 2.0, pause = 5.0
    /// Seconds that a picture may be on its way. At rest it took less than 0.1.
    static let way = 3.0
    /// A clock with seconds gives a picture at least so often. Where it did for `steady` seconds, a guest that does not answer should
    /// have gone on drawing too.
    static let tick = 1.5, steady = 5.0
    /// Nobody looked for so many seconds: this Mac slept, or the runner was held up. Then nothing is known about the time between.
    static let gap = 1.5

    private var mark: Mark?, looked = -Double.infinity, changed = 0.0, ticking = 0.0
    private var asked = -Double.infinity, waiting = false, due: Double?, silent = false, stopped = false

    /// `mayAsk` is false while the VM starts, stops or is saved. Without a mark there is no picture, as with a display that is off.
    mutating func look(_ new: Mark?, at now: Double, mayAsk: Bool) -> Step {
        let blind = now - looked > Self.gap
        looked = now
        if let new, new != mark {
            let after = now - changed, stood = stopped
            if blind || mark == nil || after > Self.tick { ticking = now }
            mark = new; changed = now; due = nil; stopped = false
            return stood ? .movesAgain(after: after) : .none
        }
        if !stopped {
            guard new != nil, mayAsk, !blind else { mark = new; changed = now; ticking = now; due = nil; return .none }
            if let due {
                guard now >= due else { return .none }
                stopped = true
                return .stopped(silent: silent)
            }
        }
        // Also while it stands still: where nothing moves by itself, only this shows that it is over.
        guard mayAsk, !waiting, now - changed >= Self.quiet, now - asked >= Self.pause else { return .none }
        waiting = true; asked = now
        return .ask
    }

    mutating func hear(_ answer: Answer, at now: Double) {
        waiting = false
        // A picture that came since the question has answered it.
        guard !stopped, changed <= asked else { return }
        silent = answer == .silent
        if answer == .drawn || silent && changed - ticking >= Self.steady { due = now + Self.way }
    }

    /// Seconds since the last new picture, while it stands still.
    func age(at now: Double) -> Double? { stopped ? now - changed : nil }
}

extension GuestConnection {
    /// Has the guest draw something that nobody sees.
    func draw(within seconds: Double = 3) async -> PictureWatch.Answer {
        guard hello.capabilities.contains(.drawing) else { return .unknown }
        do {
            let a: ScreenDrawn = try await call("screen.draw", timeout: seconds).decode()
            return a.unseen == nil ? .drawn : .unseen
        } catch { return (error as? ViyError)?.code == .timeout ? .silent : .unknown }
    }
}
