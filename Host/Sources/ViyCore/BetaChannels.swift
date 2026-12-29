import Foundation
import ViyProtocol

/// The developer beta of one macOS: two values of `com.apple.MobileAsset`, set by root. They make a Mac look for betas, and nobody has to be
/// signed in to an Apple Account.
///
/// A new macOS needs one more entry. Its values are in the macOS that belongs to the beta, as `DeveloperSeed` in SeedAudiences.plist and
/// SeedCatalogs.plist of /System/Library/PrivateFrameworks/Seeding.framework/Versions/A/Resources.
public struct BetaChannel: Equatable, Sendable {
    public let macos: Int
    public let audience, catalog: String

    /// From https://github.com/insidegui/VirtualBuddy/discussions/194: comments 6406771, 9731813, 13558615 and 17407244.
    /// Read in macOS 27.4 too: those of 27 are its own ones, those of 14 and 15 are in its lists of old ones, those of 26 are not there.
    public static let all = [
        BetaChannel(14, "77c3bd36-d384-44e8-b550-05122d7da438", "https://swscan.apple.com/content/catalogs/others/index-14seed-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog.gz"),
        BetaChannel(15, "98df7800-8378-4469-93bf-5912da21a1e1", "https://swscan.apple.com/content/catalogs/others/index-15seed-15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog.gz"),
        BetaChannel(26, "832afda4-7283-41da-a95b-75f4a151e473", "https://swscan.apple.com/content/catalogs/others/index-26seed-26-15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog.gz"),
        BetaChannel(27, "621ba5ab-54b6-4a71-891a-425ac0ce4551", "https://swscan.apple.com/content/catalogs/others/index-27seed-27-26-15-14-13-12-10.16-10.15-10.14-10.13-10.12-10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog.gz"),
    ]
    init(_ macos: Int, _ audience: String, _ catalog: String) { self.macos = macos; self.audience = audience; self.catalog = catalog }

    /// The two values for what was asked. `major` is the macOS of the VM.
    public static func values(_ r: UpdateChannelRequest, major: Int?) throws -> (audience: String, catalog: String) {
        if r.audience != nil || r.catalog != nil {
            guard let a = r.audience, let c = r.catalog, r.macos == nil else { throw ViyError(.badRequest, "Values by hand are both: audience and catalog, and then no macOS.") }
            guard UUID(uuidString: a) != nil else { throw ViyError(.badRequest, "The audience is a UUID, not \"\(a)\".") }
            guard let u = URL(string: c), u.scheme == "https", u.host()?.isEmpty == false else { throw ViyError(.badRequest, "The catalog is an address that begins with https, not \"\(c)\".") }
            return (a, c)
        }
        let known = all.map { "\($0.macos)" }.joined(separator: ", ")
        guard let wanted = r.macos ?? major else { throw ViyError(.badRequest, "The version of macOS in this VM is not known.", hint: "Say which beta: --macos, one of \(known).") }
        if let major, wanted < major { throw ViyError(.badRequest, "This VM has macOS \(major) already, and macOS never goes back to \(wanted).") }
        guard let b = all.first(where: { $0.macos == wanted }) else {
            throw ViyError(.badRequest, "The beta of macOS \(wanted) is not known here. Nothing was changed.", hint: "Known: \(known), with --macos. Other values can be given with --audience and --catalog.")
        }
        return (b.audience, b.catalog)
    }

    /// What two values of a VM mean.
    public static func channel(audience: String?, catalog: String?) -> UpdateChannel {
        if audience == nil, catalog == nil { return UpdateChannel(kind: .release) }
        let known = all.first { $0.audience == audience && $0.catalog == catalog }
        return UpdateChannel(kind: known == nil ? .own : .beta, macos: known?.macos, audience: audience, catalog: catalog)
    }
}

/// Reads what `softwareupdate --list` prints.
public enum OfferList {
    /// Versions of macOS, the newest first. Throws when the text is neither a list nor the word that there is none.
    public static func read(_ text: String) throws -> [MacOffer] {
        var out: [MacOffer] = [], label: String?, listed = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Software Update found") { listed = true }
            if let m = line.wholeMatch(of: /\* Label: (.+)/) { label = String(m.output.1); continue }
            guard line.hasPrefix("Title: "), let l = label else { continue }
            label = nil
            if let o = offer(l, line) { out.append(o) }
        }
        guard listed || text.contains("No new software available") else {
            let said = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "Software Update Tool" && !$0.hasPrefix("Finding available") }
            throw ViyError(.updateFailed, "macOS could not ask Apple: \(said.isEmpty ? "softwareupdate said nothing" : String(said.joined(separator: " ").prefix(300)))", hint: "Does the VM have a network? See: viy exec <vm> -- /usr/sbin/softwareupdate --list")
        }
        return out.sorted { newer($0, $1) }
    }

    private static func offer(_ label: String, _ line: String) -> MacOffer? {
        // A title may hold commas, so each part goes up to the name of the next one.
        guard let title = line.firstMatch(of: #/^Title: (.+?), Version: /#)?.output.1, title.hasPrefix("macOS "), let version = line.firstMatch(of: /, Version: ([^,]*)/)?.output.1 else { return nil }
        let build = label.firstMatch(of: /-(\d{2}[A-Z]\d+[a-z]?)$/).map { String($0.output.1) }
        let size = line.firstMatch(of: /, Size: (\d+)(?:KiB|K)/).flatMap { Int64($0.output.1) }.map { $0 * 1024 }
        let beta = build.map(MacBuild.isBeta) == true || title.contains(/\b(?:Beta|RC|Release Candidate)\b/)
        return MacOffer(label: label, title: String(title), version: version.trimmingCharacters(in: .whitespaces), build: build, size: size, beta: beta)
    }

    static func newer(_ a: MacOffer, _ b: MacOffer) -> Bool {
        let by = a.version.compare(b.version, options: .numeric)
        return by == .orderedSame ? (a.build ?? "").compare(b.build ?? "", options: .numeric) == .orderedDescending : by == .orderedDescending
    }

    /// The one to install. Another major version is a big step, so it is taken only when it was asked for: by `macos`, or by the channel.
    public static func choose(_ offers: [MacOffer], _ macos: Int?, now: MacBuild, channel: UpdateChannel) throws -> MacOffer {
        let wanted = macos ?? channel.macos.map { max($0, now.major ?? 0) } ?? now.major
        if let o = offers.first(where: { $0.major == wanted }) { return o }
        guard !offers.isEmpty else {
            throw ViyError(.updateNotOffered, "Apple offers nothing newer than \(now.words) in the channel \"\(channel.words)\". Nothing was installed.", hint: channel.kind == .release ? "For a beta: viy update channel <vm> beta" : "Apple may have no newer beta now. Try again later, or go back: viy update channel <vm> release")
        }
        throw ViyError(.updateNotOffered, "Apple offers no macOS \(wanted.map(String.init) ?? "of this version") now, but \(offers.map(\.words).joined(separator: "; ")). Nothing was installed.", hint: "To take another major version, name it: --macos \(offers[0].major.map(String.init) ?? "<number>")")
    }
}
