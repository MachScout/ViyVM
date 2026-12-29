import Foundation
import ViyCore
import ViyProtocol

/// What General, Software Update in System Settings shows. The list of offers was seen in 14.6.1, 15.6.1, 26.6.2 and 27.3.1, a whole update only in
/// 27.3.1: "Update Now", the password, and an hour later a restart that nobody had to press for. It asked for no license there. Names of the rest were
/// read in macOS 27.4. Where they are not the same, nothing is pressed, and the error tells what is there.
@MainActor struct UpdatePanel {
    static let link = "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
    /// Buttons that begin an installation, or go on with one that is downloaded.
    static let install: Set = ["Update Now", "Upgrade Now", "Install Now", "Restart Now"]
    /// Buttons in sheets that lead on. Agreeing to the license is among them, so whoever begins has to have agreed.
    static let onward = install.union(["Agree", "Continue", "Update", "Upgrade", "Install", "Restart"])
    /// Leads to the button for one of several offers. In macOS 14 a sentence stands before it: "Once downloaded, this update will take about 20 minutes
    /// to install. More Info…".
    static let more = ["More Info…", "More info…", "More Info..."]
    /// Who asks for the password, and how; words of LocalAuthentication and SecurityAgent in 27.4. In 27.3.1 it was System Settings itself that asked,
    /// and then it needs no words.
    static let agents = [SettingsRun.agent, "com.apple.LocalAuthentication.UIAgent"]
    static let asks = ["Software Update", "System Settings", "Software Update Settings"].flatMap { n in ["\(n) is trying to authenticate user.", "\(n) is trying to install Apple software.", "\(n) is trying to install an update."] }
    /// Texts of failures, by how they begin or what they hold.
    static let failures = ["Unable to check for updates", "Unable to download", "Unable to install", "Unable to prepare", "An error occurred", "Updates Not Installed", "Update Not Installed", "More Storage Required", "Failed to", "not enough free space"]

    let tree: ElementTree
    let offer: MacOffer
    var all: [ElementInfo] { tree.elements }
    init(_ tree: ElementTree, _ offer: MacOffer) { self.tree = tree; self.offer = offer }

    private func texts(_ r: Range<Int>) -> [String] { r.compactMap { SettingsRun.says(all[$0]) }.filter { !$0.isEmpty } }
    private static func isEnabled(_ e: ElementInfo) -> Bool { e.role == "Button" && !e.states.contains("disabled") }

    /// Whether a text names this offer; nil when it names no version of macOS at all.
    func names(_ text: String) -> Bool? {
        guard let v = text.firstMatch(of: /macOS\D*?(\d+(?:\.\d+)*)/)?.output.1 else { return nil }
        func full(_ s: some StringProtocol) -> [Int] { var n = s.split(separator: ".").compactMap { Int($0) }; while n.count < 3 { n.append(0) }; return n }
        return full(v) == full(offer.version)
    }

    /// The sheet in front, if there is one.
    var sheet: Range<Int>? { all.lastIndex { $0.role == "Sheet" }.map { tree.inside($0) } }

    /// The button that installs this offer. Several versions can be offered at once, each with a button of the same name, so what stands before a
    /// button has to name this one. In a sheet that names none it is the one that was opened.
    var button: ElementInfo? { find { Self.install.contains($0.name ?? "") || $0.identifier?.hasSuffix("InstallNowButton") == true } }
    var details: ElementInfo? { sheet == nil ? find { b in Self.more.contains { b.name?.hasSuffix($0) == true } } : nil }
    private func find(_ fits: (ElementInfo) -> Bool) -> ElementInfo? {
        let place = sheet ?? all.indices
        for i in place where Self.isEnabled(all[i]) && fits(all[i]) {
            if texts(before(i, in: place)).last(where: { names($0) != nil }).flatMap(names) ?? (sheet != nil) { return all[i] }
        }
        return nil
    }
    /// What belongs to the same offer. From macOS 15 on each offer is a group. In 14 they lie one below the other, and "Also available" stands between
    /// a newer macOS and the rest. Without this "Update Now" of Safari counts as that of the macOS above it, as soon as this one has none any more.
    private func before(_ i: Int, in place: Range<Int>) -> Range<Int> {
        let group = (place.lowerBound..<i).last { all[$0].role == "Group" && tree.inside($0).contains(i) && !texts($0..<i).isEmpty }
        let heading = all[place.lowerBound..<i].lastIndex { $0.role == "Heading" }
        return max(group ?? place.lowerBound, heading ?? place.lowerBound)..<i
    }

    /// What leads on in a sheet: the license, or one more "are you sure".
    var next: ElementInfo? {
        guard let s = sheet else { return nil }
        // One that is about another version was not opened by this way.
        guard texts(s).compactMap(names).allSatisfy({ $0 }) || all[s].contains(where: { $0.name == "Agree" }) else { return nil }
        return all[s].last { Self.isEnabled($0) && (Self.onward.contains($0.name ?? "") || $0.identifier?.hasSuffix("AgreeButton") == true || $0.identifier?.hasSuffix("InstallButton") == true) }
    }

    var check: ElementInfo? { sheet == nil ? all.first { Self.isEnabled($0) && ($0.name == "Check for Updates" || $0.identifier?.hasSuffix("CheckForUpdatesButton") == true) } : nil }

    var failure: String? { texts(all.indices).first { t in Self.failures.contains { t.localizedCaseInsensitiveContains($0) } } }

    /// How far the download or the preparation is; nil when none goes on.
    var progress: (percent: Int?, note: String?)? {
        let bar = all.first { $0.role == "ProgressIndicator" && $0.identifier?.contains("Scan") != true }
        // macOS 27 puts all of it into the name of the bar: "Downloading macOS 27.4 Beta…, 2.57 GB of 5.18 GB — About 2 minutes remaining".
        let named = bar?.name.flatMap { n in n.firstRange(of: "…, ").map { String(n[$0.upperBound...]) } }
        let note = texts(all.indices).first { $0.contains(/(?i)\bremaining\b|^(?:Downloading|Preparing|Installing|Verifying)\b/) } ?? named
        // While macOS only looks for updates there is a bar too, but nothing says that something is on its way.
        guard note != nil || all.contains(where: { $0.identifier?.hasPrefix("InstallingView") == true }) else { return nil }
        let value: Double? = switch bar?.value { case .int(let v): Double(v); case .double(let v): v; default: nil }
        // Some bars go to 1 and some to 100. A whole 1 is nearly nothing of 100 or all of 1, so it tells nothing.
        let percent = value.flatMap { v in v == 1 ? nil : Int((v < 1 ? v * 100 : v).rounded()) }
        return (percent.flatMap { (0...100).contains($0) ? $0 : nil }, note.map { String($0.prefix(120)) })
    }
}
