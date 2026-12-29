import Foundation

/// A version of macOS with its build. The build tells a beta from a release.
public struct MacBuild: Codable, Equatable, Sendable {
    public var version: String
    public var build: String?
    public init(version: String, build: String? = nil) { self.version = version; self.build = build }

    public var major: Int? { Int(version.prefix { $0.isNumber }) }
    /// Nil when the build is not known.
    public var isBeta: Bool? { build.map(Self.isBeta) }
    public var words: String { "macOS \(version)" + (build.map { " (\($0))" } ?? "") + (isBeta == true ? ", a beta" : "") }

    /// Builds of betas have a number from 5000 on and a letter at the end: 26D5036l. Releases have small numbers (26C60), and Background Security
    /// Improvements large ones (25D771280a). A release candidate has the build of a release. Seen on builds from 15.4 to 27.4.
    public static func isBeta(_ build: String) -> Bool { build.wholeMatch(of: /\d{2}[A-Z]5\d{3}[a-z]/) != nil }
}

/// A version of macOS that Apple offers to a VM.
public struct MacOffer: Codable, Equatable, Sendable {
    /// As `softwareupdate` writes it.
    public var label, title: String
    public var version: String
    public var build: String?
    /// Bytes to download.
    public var size: Int64?
    /// Betas and release candidates.
    public var beta: Bool
    public init(label: String, title: String, version: String, build: String? = nil, size: Int64? = nil, beta: Bool) {
        self.label = label; self.title = title; self.version = version; self.build = build; self.size = size; self.beta = beta
    }
    public var major: Int? { MacBuild(version: version).major }
    public var words: String { title + (build.map { " (\($0))" } ?? "") + (size.map { String(format: ", %.1f GB", Double($0) / 1e9) } ?? "") }

    /// Bytes that have to be free. macOS keeps what it downloads next to what it makes of it. A guess on the low side: macOS itself says no when it needs more.
    public var room: Int64 { (size ?? 0) * 3 / 2 + 5_000_000_000 }
}

/// Where a VM gets its updates from.
public struct UpdateChannel: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case release, beta
        /// Values that ViyVM does not know: another beta, or something set by hand.
        case own
    }
    public var kind: Kind
    /// For a beta: of which macOS.
    public var macos: Int?
    public var audience, catalog: String?
    public init(kind: Kind, macos: Int? = nil, audience: String? = nil, catalog: String? = nil) { self.kind = kind; self.macos = macos; self.audience = audience; self.catalog = catalog }
    public var words: String {
        switch kind {
        case .release: "release"
        case .beta: "developer beta" + (macos.map { " of macOS \($0)" } ?? "")
        case .own: "own values (audience \(audience ?? "not set"), catalog \(catalog ?? "not set"))"
        }
    }
}

/// `vm.update_status`
public struct UpdateStatusRequest: Codable, Equatable, Sendable {
    /// False leaves out the question to Apple, which takes up to some minutes.
    public var ask: Bool?
    public init(ask: Bool? = nil) { self.ask = ask }
    /// Seconds that a client waits for the answer: Apple is given five minutes.
    public static let patience = 400.0
}

/// `vm.update_channel`
public struct UpdateChannelRequest: Codable, Equatable, Sendable {
    public var channel: UpdateChannel.Kind
    /// The beta of which macOS; that of the VM without it.
    public var macos: Int?
    /// By hand, for a beta that is not in the table.
    public var audience, catalog: String?
    public init(channel: UpdateChannel.Kind, macos: Int? = nil, audience: String? = nil, catalog: String? = nil) { self.channel = channel; self.macos = macos; self.audience = audience; self.catalog = catalog }
    /// From words of a person or of an agent. Values by hand need no name of a channel of their own.
    public init(word: String, macos: Int? = nil, audience: String? = nil, catalog: String? = nil) throws {
        let hand = audience != nil || catalog != nil
        guard let kind = UpdateChannel.Kind(rawValue: word.lowercased()), kind != .own else { throw ViyError(.badRequest, "There is no channel \"\(word)\".", hint: "Channels: beta, release") }
        self.init(channel: kind == .beta && hand ? .own : kind, macos: macos, audience: audience, catalog: catalog)
    }
    /// It asks Apple up to three times.
    public static let patience = 1000.0
}

/// `vm.update_install`
public struct UpdateInstallRequest: Codable, Equatable, Sendable {
    /// Needed for another major version than the VM and its channel have.
    public var macos: Int?
    /// Apple's license for the new version is shown on the way, and somebody has to have agreed to it.
    public var acceptLicense: Bool?
    public init(macos: Int? = nil, acceptLicense: Bool? = nil) { self.macos = macos; self.acceptLicense = acceptLicense }
    public static let patience = 450.0
}

/// `vm.update_progress`: answers when something has changed since `since`, or after `seconds`.
public struct UpdateProgressRequest: Codable, Equatable, Sendable {
    public var since: Int?
    public var seconds: Double?
    /// Only a new phase or the end counts, not each percent.
    public var phases: Bool?
    public init(since: Int? = nil, seconds: Double? = nil, phases: Bool? = nil) { self.since = since; self.seconds = seconds; self.phases = phases }
}

public struct UpdateStatus: Codable, Equatable, Sendable {
    public var now: MacBuild
    public var channel: UpdateChannel
    /// Bytes that are free in the VM; nil when that could not be read.
    public var free: Int64?
    /// Newest first. Nil when it is not known, and `unknown` says why.
    public var offers: [MacOffer]?
    public var unknown: String?
    /// The installation that goes on, or the last one since the VM was started.
    public var progress: UpdateProgress?
    public init(now: MacBuild, channel: UpdateChannel, free: Int64? = nil, offers: [MacOffer]? = nil, unknown: String? = nil, progress: UpdateProgress? = nil) {
        self.now = now; self.channel = channel; self.free = free; self.offers = offers; self.unknown = unknown; self.progress = progress
    }

    public var lines: [String] {
        var out = [now.words, "channel: \(channel.words)"]
        out.append("free in the VM: " + (free.map { String(format: "%.1f GB", Double($0) / 1e9) } ?? "unknown"))
        if let offers {
            out += offers.map { "offered: \($0.words)" }
            // "Nothing" alone would leave open whether the channel works.
            if channel.kind != .release, !offers.contains(where: \.beta) { out.append("Apple offers no beta now.") } else if offers.isEmpty { out.append("Apple offers nothing newer.") }
            // Seen after the update to 27.4 beta: a minute after the first login macOS "clears out MobileAsset preference overrides".
            if channel.kind == .release, now.isBeta == true { out.append("The beta that is installed stays until a newer release comes. macOS leaves the beta channel after each update; for the next beta switch to it again.") }
        } else if let unknown { out.append("offered: unknown, \(unknown)") }
        if let progress { out += progress.lines }
        return out
    }
}

/// How far an installation is.
public struct UpdateProgress: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable, CaseIterable {
        /// Going through System Settings.
        case settings
        case downloading
        /// The user is logged out, and macOS gets ready to restart.
        case preparing
        /// The VM restarts, maybe several times, and says nothing.
        case restarting
        /// The new version runs, and its desktop is waited for.
        case starting
        case done, failed

        public var ended: Bool { self == .done || self == .failed }
        /// From here on switching the VM off could break macOS in it.
        public var isDelicate: Bool { [.preparing, .restarting, .starting].contains(self) }
        public var words: String {
            switch self {
            case .settings: "going through System Settings"
            case .downloading: "downloading and preparing"
            case .preparing: "getting ready to restart"
            case .restarting: "the VM restarts and is silent, for 3 to 40 minutes"
            case .starting: "the new version runs, waiting for its desktop"
            case .done: "installed"
            case .failed: "failed"
            }
        }
    }
    public var phase: Phase
    public var from: MacBuild
    public var offer: MacOffer
    /// What runs now, once the new version has answered.
    public var to: MacBuild?
    /// Of the download, as System Settings shows it.
    public var percent: Int?
    /// What macOS says about the time, or something else worth knowing.
    public var note: String?
    /// Whether the guest tools still have the permission; known at the end.
    public var accessibility: Bool?
    public var error: ViyError?
    public var seconds: Double
    /// Seconds for which the download has shown nothing new, once they are many.
    public var still: Double?
    /// Counts the changes.
    public var change: Int
    public init(phase: Phase = .settings, from: MacBuild, offer: MacOffer, to: MacBuild? = nil, percent: Int? = nil, note: String? = nil, accessibility: Bool? = nil, error: ViyError? = nil, seconds: Double = 0, change: Int = 0) {
        self.phase = phase; self.from = from; self.offer = offer; self.to = to; self.percent = percent; self.note = note; self.accessibility = accessibility; self.error = error; self.seconds = seconds; self.change = change
    }

    /// The same, so many seconds after the beginning. 27.3.1 stood at 98 % and "About 5 minutes remaining" for 51 minutes while it checked its files, and
    /// whoever takes that for a hang and switches the VM off has to begin again.
    public func at(_ passed: Double) -> Self {
        guard !phase.ended else { return self }
        var p = self
        if phase == .downloading, passed - seconds >= 300 { p.still = passed - seconds }
        p.seconds = passed
        return p
    }

    private static func time(_ seconds: Double) -> String { seconds < 90 ? "\(Int(seconds)) s" : "\(Int((seconds / 60).rounded())) min" }
    private var time: String { Self.time(seconds) }
    /// In one line, for a list of steps.
    public var line: String {
        switch phase {
        case .done: "\(to?.words ?? offer.title) is installed; it was \(from.words). It took \(time)."
        case .failed: "The update to \(offer.title) failed after \(time): \(error?.message ?? "nobody knows why")"
        default: "\(offer.title): \(phase.words)" + (percent.map { ", \($0) %" } ?? "") + (note.map { ", \($0)" } ?? "") + " (\(time))" + (still.map { ". Nothing has moved for \(Self.time($0)), which is usual: macOS checks its files now, and that may take an hour" } ?? "")
        }
    }
    public var lines: [String] {
        guard phase == .done else { return [line] + (error?.hint.map { [$0] } ?? []) }
        return [line, "Accessibility of the guest tools: \(accessibility.map { $0 ? "yes" : "no" } ?? "unknown")"] + (note.map { [$0] } ?? [])
    }
}

extension ViyError.Code {
    /// Apple offers nothing that fits what was asked for.
    public static let updateNotOffered = Self(rawValue: "update_not_offered")
    public static let updateFailed = Self(rawValue: "update_failed")
    /// macOS is being updated now; what would disturb that is refused.
    public static let updateRunning = Self(rawValue: "update_running")
}
