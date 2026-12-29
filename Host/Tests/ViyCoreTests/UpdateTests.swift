import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

@Suite struct UpdateTests {
    private func code(_ body: () throws -> Any) -> ViyError.Code? { do { _ = try body(); return nil } catch { return (error as? ViyError)?.code } }

    @Test func theBuildTellsABeta() {
        for b in ["26D5036l", "26C5056a", "25A5279m", "25B5042k"] { #expect(MacBuild.isBeta(b), "\(b)") }
        // Releases, and a Background Security Improvement.
        for b in ["26C60", "26B131", "25F84", "23G93", "25D771280a", ""] { #expect(!MacBuild.isBeta(b), "\(b)") }
        #expect(MacBuild(version: "27.4", build: "26D5036l").words == "macOS 27.4 (26D5036l), a beta" && MacBuild(version: "27.4").isBeta == nil && MacBuild(version: "27.4").major == 27)
    }

    @Test func theTableIsWhole() throws {
        #expect(BetaChannel.all.map(\.macos) == [14, 15, 26, 27] && Set(BetaChannel.all.map(\.audience)).count == 4)
        for b in BetaChannel.all {
            #expect(UUID(uuidString: b.audience) != nil && b.catalog.contains("/index-\(b.macos)seed-\(b.macos)-") && b.catalog.hasSuffix(".merged-1.sucatalog.gz"))
            #expect(BetaChannel.channel(audience: b.audience, catalog: b.catalog).macos == b.macos)
            #expect(try BetaChannel.values(.init(channel: .beta), major: b.macos) == (b.audience, b.catalog))
        }
        #expect(BetaChannel.channel(audience: nil, catalog: nil).kind == .release)
        // Half of one and half of another is neither.
        #expect(BetaChannel.channel(audience: BetaChannel.all[0].audience, catalog: BetaChannel.all[1].catalog).kind == .own && BetaChannel.channel(audience: BetaChannel.all[0].audience, catalog: nil).kind == .own)
    }

    @Test func aBetaOfANewerMacOSIsTakenByNumberAndNeverAnOlderOne() throws {
        #expect(try BetaChannel.values(.init(channel: .beta, macos: 27), major: 26).audience == BetaChannel.all[3].audience)
        #expect(code { try BetaChannel.values(.init(channel: .beta, macos: 26), major: 27) } == .badRequest)
        #expect(code { try BetaChannel.values(.init(channel: .beta), major: 13) } == .badRequest)
        #expect(code { try BetaChannel.values(.init(channel: .beta), major: nil) } == .badRequest)
        let own = (audience: UUID().uuidString, catalog: "https://swscan.apple.com/x.sucatalog.gz")
        #expect(try BetaChannel.values(.init(channel: .own, audience: own.audience, catalog: own.catalog), major: 28) == own)
        for bad in [UpdateChannelRequest(channel: .own, audience: own.audience), .init(channel: .own, audience: "x", catalog: own.catalog), .init(channel: .own, audience: own.audience, catalog: "http://x"), .init(channel: .own, macos: 27, audience: own.audience, catalog: own.catalog)] {
            #expect(code { try BetaChannel.values(bad, major: 27) } == .badRequest)
        }
    }

    /// Real: of 27.4, which had nothing newer. It prints the last line to the other output.
    private static let nothing = "Software Update Tool\n\nFinding available software\n\nNo new software available.\n"
    /// Real, as people have published it, of a Mac with macOS 14.
    private static let sonoma = """
    Software Update Tool

    Finding available software
    Software Update found the following new or updated software:
    * Label: macOS Sonoma 14.6.1-23G93
    \tTitle: macOS Sonoma 14.6.1, Version: 14.6.1, Size: 1505440KiB, Recommended: YES, Action: restart,\u{20}
    * Label: Safari17.6VenturaAuto-17.6
    \tTitle: Safari, Version: 17.6, Size: 163892KiB, Recommended: YES,\u{20}
    """
    /// Assumed: the words are those that softwareupdate of 27.4 holds, but no list with a beta was seen.
    private static let betas = """
    Software Update found the following new or updated software:
    * Label: macOS Tahoe 26.5-25F84
    \tTitle: macOS Tahoe 26.5, Version: 26.5, Size: 4200000KiB, Recommended: YES, Action: restart,\u{20}
    * Label: macOS 27.4 Beta-26D5036l
    \tTitle: macOS 27.4 Beta, Version: 27.4, Size: 8000000KiB, Recommended: YES, Deferred: YES, Action: restart,\u{20}
    * Label: macOS Tahoe 26.6 RC-25G70
    \tTitle: macOS Tahoe 26.6 RC, Version: 26.6, Size: 4300000KiB, Recommended: YES, Action: restart,\u{20}
    """

    @Test func theListIsRead() throws {
        #expect(try OfferList.read(Self.nothing).isEmpty)
        #expect(try OfferList.read(Self.sonoma) == [MacOffer(label: "macOS Sonoma 14.6.1-23G93", title: "macOS Sonoma 14.6.1", version: "14.6.1", build: "23G93", size: 1_505_440 * 1024, beta: false)])
        let all = try OfferList.read(Self.betas)
        #expect(all.map(\.version) == ["27.4", "26.6", "26.5"] && all.map(\.beta) == [true, true, false] && all.map(\.build) == ["26D5036l", "25G70", "25F84"])
        // A label without a build, as another version might write it.
        let bare = try OfferList.read("Software Update found the following new or updated software:\n* Label: macOS X\n\tTitle: macOS X 28.0 Beta 2, Version: 28.0, Size: 9K, Recommended: YES,")
        #expect(bare.first?.build == nil && bare.first?.beta == true && bare.first?.size == 9 * 1024)
        // Silence and failures are not "nothing newer".
        for bad in ["", "Software Update Tool\n\nFinding available software\nScan finished with error: The Internet connection appears to be offline."] { #expect(code { try OfferList.read(bad) } == .updateFailed) }
        do { _ = try OfferList.read("Software Update Tool\nScan finished with error: offline"); Issue.record("read") } catch let e as ViyError { #expect(e.message.hasSuffix("Scan finished with error: offline")) }
    }

    @Test func anotherMajorVersionIsInstalledOnlyWhenAskedFor() throws {
        let all = try OfferList.read(Self.betas), now = MacBuild(version: "26.4", build: "25E10"), release = UpdateChannel(kind: .release)
        #expect(try OfferList.choose(all, nil, now: now, channel: release).version == "26.6")
        #expect(try OfferList.choose(all, 27, now: now, channel: release).version == "27.4")
        #expect(try OfferList.choose(all, nil, now: now, channel: UpdateChannel(kind: .beta, macos: 27)).version == "27.4")
        #expect(code { try OfferList.choose([], nil, now: now, channel: release) } == .updateNotOffered)
        do { _ = try OfferList.choose([all[0]], nil, now: now, channel: release); Issue.record("chosen") } catch let e as ViyError { #expect(e.code == .updateNotOffered && e.hint?.contains("--macos 27") == true) }
    }

    @Test func theAnswerSaysWhatIsOffered() throws {
        let beta = MacBuild(version: "27.4", build: "26D5036l"), channel = BetaChannel.channel(audience: BetaChannel.all[3].audience, catalog: BetaChannel.all[3].catalog)
        #expect(UpdateStatus(now: beta, channel: channel, offers: []).lines.contains("Apple offers no beta now."))
        #expect(UpdateStatus(now: beta, channel: .init(kind: .release), free: 30_000_000_000, offers: []).lines == ["macOS 27.4 (26D5036l), a beta", "channel: release", "free in the VM: 30.0 GB", "Apple offers nothing newer.", "The beta that is installed stays until a newer release comes. macOS leaves the beta channel after each update; for the next beta switch to it again."])
        let unknown = UpdateStatus(now: beta, channel: channel, unknown: "no network").lines
        #expect(unknown.contains("offered: unknown, no network") && unknown.contains("free in the VM: unknown") && !unknown.contains { $0.contains("no beta") })
        let offer = try OfferList.read(Self.betas)[0]
        var p = UpdateProgress(phase: .downloading, from: MacBuild(version: "26.4", build: "25E10"), offer: offer, percent: 40, note: "About 5 minutes remaining", seconds: 300)
        #expect(p.line == "macOS 27.4 Beta: downloading and preparing, 40 %, About 5 minutes remaining (5 min)")
        // 98 % for an hour is no hang.
        #expect(p.at(599).still == nil && p.at(599).line.hasSuffix("(10 min)"))
        #expect(p.at(1700).still == 1400 && p.at(1700).line == "macOS 27.4 Beta: downloading and preparing, 40 %, About 5 minutes remaining (28 min). Nothing has moved for 23 min, which is usual: macOS checks its files now, and that may take an hour")
        var r = p; r.phase = .restarting
        #expect(r.at(5000).still == nil && r.at(5000).seconds == 5000)
        p.phase = .done; p.to = beta; p.note = nil
        #expect(p.at(5000) == p, "it took what it took")
        #expect(p.lines == ["macOS 27.4 (26D5036l), a beta is installed; it was macOS 26.4 (25E10). It took 5 min.", "Accessibility of the guest tools: unknown"])
        p.phase = .failed; p.error = ViyError(.updateFailed, "It broke.", hint: "Look.")
        #expect(p.lines == ["The update to macOS 27.4 Beta failed after 5 min: It broke.", "Look."])
    }
}
