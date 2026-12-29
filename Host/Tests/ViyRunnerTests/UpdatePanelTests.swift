import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

/// Software Update as `viy elements --ids` told it in new VMs, without what nothing here looks at. In 26.6.2 it was as in 15.6.1.
@MainActor private enum Seen {
    /// 14.6.1. What lies below each other is not in groups, and the sentence before "More Info…" belongs to the button.
    static let sonoma = """
        a-1  StaticText #IconAndTextView.UpdateTitleText = "macOS 27.3.1" 566,174 82×16
        a-2  StaticText #IconAndTextView.UpdateVersionText.MajorUpdate = "27.3.1 — 14.41 GB" 566,192 92×14
        a-3  Button "Upgrade Now" #IconAndTextView.UpgradeNowButton (press) 876,174 83×16
        a-4  Button "More Info…" #PrimaryUpdateBannerView.MoreInfoText 528,557 59×14
        a-5  Heading "Also available" #UpdatesAvailableView.AlsoAvailableHeaderText 528,611 87×16
        a-6  StaticText = "macOS Sonoma 14.8.10 and 1 more…" 528,647 193×14
        a-7  Button "Once downloaded, this update will take about 20 minutes to install. More Info…" #UpdatesAvailableInstallLaterView.MoreInfoText 528,663 414×14
        """
    /// What this "More Info…" opens.
    static let sonomaSheet = """

        b-1  Sheet 345,186 590×381
        b-2    Heading "Available Updates" #MoreInfoView.HeaderText 375,206 117×16
        b-3    CheckBox #MoreInfoView.UpdateTable.SelectedToggle = 1 (press) 375,247 14×14
        b-4    StaticText = "macOS Sonoma 14.8.10" 412,246 143×16
        b-5    StaticText = "14.8.10" 686,246 43×16
        b-6    CheckBox #MoreInfoView.UpdateTable.SelectedToggle = 1 (press) 375,271 14×14
        b-7    StaticText = "Safari" 412,270 35×16
        b-8    StaticText = "26.6.1" 686,270 36×16
        b-9    StaticText #MoreInfoView.SelectedTitle = "macOS Sonoma 14.8.10" 373,310 156×16
        b-10    Button "Close" #MoreInfoView.CloseButton (press) 733,528 75×16
        b-11    Button "Update Now" #MoreInfoView.InstallNowButton (press) 832,528 75×16
        """
    static let sequoia = """
        a-1  Group #PrimaryUpdates.Header 527,126 439×32
        a-2    StaticText #HeaderTitle = "macOS 27.3.1" 566,126 82×16
        a-3    StaticText #HeaderDescription = "27.3.1 — 13.13 GB" 566,144 92×14
        a-4    Button "Upgrade Tonight" #InstallTonightButton (press) 717,132 118×20
        a-5    Button "Upgrade Now" #InstallNowButton (press) 843,132 99×20
        a-6    Button "Info" #UpdatesAvailableInstallLaterView.MoreInfoText (press) 951,135 15×15
        a-7  Heading "Also Available" #AlsoAvailableHeader 528,638 88×16
        a-8  Group #SecondaryUpdates.Header 527,674 439×46
        a-9    StaticText #HeaderTitle = "Other Updates" 566,674 89×16
        a-10    StaticText #HeaderDescription = "macOS Sequoia 15.8.5 and 1 more…" 566,692 144×28
        a-11    Button "Update Tonight" #InstallTonightButton (press) 733,687 110×20
        a-12    Button "Update Now" #InstallNowButton (press) 851,687 91×20
        a-13  StaticText = "Installed" 528,750 52×16
        a-14  StaticText #InstalledVersion = "macOS Sequoia 15.6.1" 833,750 134×16
        """
    static let sequoiaBeta = """
        a-1  Group #PrimaryUpdates.Header 527,126 439×32
        a-2    StaticText #HeaderTitle = "macOS Sequoia 15.8.6" 566,126 136×16
        a-3    StaticText #HeaderDescription = "15.8.6 — 15.6 GB" 566,144 88×14
        a-4    Button "Update Now" #InstallNowButton (press) 851,132 91×20
        a-5  Group #PrimaryUpdates.Footer 528,280 414×14
        a-6    StaticText #UpdateFooterText = "Once downloaded, this update will take about 20 minutes to install. More Info…" 528,280 414×14
        a-7  Heading "Also Available" #AlsoAvailableHeader 528,335 88×16
        a-8  Group #SecondaryUpdates.Header 528,371 438×32
        a-9    StaticText #HeaderTitle = "Safari" 528,371 35×16
        a-10    StaticText #HeaderDescription = "27.3.1 — 248.5 MB" 528,389 96×14
        a-11    Button "Update Now" #InstallNowButton (press) 851,377 91×20
        """
    static let goldenGate = """
        a-1  StaticText #UpToDateView.StatusText.UpToDate = "Your Mac is up to date." 570,140 139×16
        a-2  StaticText #UpToDateView.CurrentOSText.WithBuildVersion = "macOS Golden Gate 27.3.1" 570,158 139×16
        a-3  Button "Check for Updates" #CheckForUpdatesButton (press) 842,145 138×24
        """
    static let goldenGateBeta = """
        a-1  Group #PrimaryUpdates.Header 531,140 448×34
        a-2    StaticText #HeaderTitle = "macOS 27.4 Beta" 570,140 104×16
        a-3    StaticText #HeaderDescription = "5.18 GB" 570,158 41×16
        a-4    Button "Update Now" #InstallNowButton (press) 856,145 99×24
        a-5  StaticText #InstalledVersion = "macOS Golden Gate 27.3.1" 819,303 161×16
        """
    static let goldenGateLoads = """
        a-1  Image "AboutThisMacRoundel" #InstallingView.UpdateIcon 531,152 32×32
        a-2  ProgressIndicator "Downloading macOS 27.4 Beta…, 718.3 MB of 5.18 GB — About 3 minutes remaining" #InstallingView.ProgressView = 0.21 570,140 387×55
        a-3  Button "Close" #InstallingView.CancelButton (press) 966,163 13×13
        a-4  StaticText = "Installed" 532,225 52×16
        a-5  StaticText #InstalledVersion = "macOS Golden Gate 27.3.1" 819,225 161×16
        """

    static func panel(_ lines: String, _ version: String, without gone: String? = nil) throws -> UpdatePanel {
        let line = /(\S+)  ( *)(\w+)(?: "([^"]*)")?(?: #(\S+))?(?: = (?:"([^"]*)"|([\d.]+)))?(?: \((\w+)\))? (\d+),(\d+) (\d+)×(\d+)/
        let all = try lines.split(separator: "\n").map { l in
            let m = try #require(l.wholeMatch(of: line), "\(l)").output
            func n(_ s: Substring) -> Double { Double(s) ?? 0 }
            let value = m.6.map { JSONValue.string(String($0)) } ?? m.7.flatMap { n in Int64(n).map(JSONValue.int) ?? Double(n).map(JSONValue.double) }
            return ElementInfo(ref: String(m.1), depth: 1 + m.2.count / 2, role: String(m.3), name: m.4.map(String.init), identifier: m.5.map(String.init), value: value,
                               actions: m.8.map { [String($0)] } ?? [], frame: Rect(x: n(m.9), y: n(m.10), width: n(m.11), height: n(m.12)))
        }.filter { $0.ref != gone }
        return UpdatePanel(ElementTree([ElementInfo(ref: "w", depth: 0, role: "Window")] + all), MacOffer(label: "", title: "macOS \(version)", version: version, beta: false))
    }
}

@Suite @MainActor struct UpdatePanelTests {
    @Test func theOfferIsFoundInRealPanels() throws {
        #expect(try Seen.panel(Seen.sonoma, "27.3.1").button?.ref == "a-3")
        #expect(try Seen.panel(Seen.sequoia, "27.3.1").button?.ref == "a-5" && Seen.panel(Seen.sequoia, "15.8.5").button?.ref == "a-12")
        #expect(try Seen.panel(Seen.sequoiaBeta, "15.8.6").button?.ref == "a-4" && Seen.panel(Seen.goldenGateBeta, "27.4").button?.ref == "a-4")
        let current = try Seen.panel(Seen.goldenGate, "27.4")
        #expect(current.button == nil && current.details == nil && current.check?.ref == "a-3" && current.failure == nil && current.progress == nil)
    }

    /// Update Now is only in the sheet, and the way there is a link at the end of a sentence.
    @Test func inMacOS14TheUpdateOfTheSameVersionIsBehindMoreInfo() throws {
        let p = try Seen.panel(Seen.sonoma, "14.8.10")
        #expect(p.button == nil && p.details?.ref == "a-7" && p.details?.actions == [])
        let open = try Seen.panel(Seen.sonoma + Seen.sonomaSheet, "14.8.10")
        #expect(open.button?.ref == "b-11" && open.next?.ref == "b-11" && open.details == nil)
        // Somebody opened that of another version.
        let other = try Seen.panel(Seen.sonoma + Seen.sonomaSheet, "27.3.1")
        #expect(other.button == nil && other.next == nil)
    }

    /// Safari has the same button, and numbers like those of macOS.
    @Test func theButtonOfSafariIsNotTaken() throws {
        #expect(try Seen.panel(Seen.sequoiaBeta, "15.8.6", without: "a-4").button == nil)
        #expect(try Seen.panel(Seen.sequoiaBeta, "27.3.1").button == nil)
        let safari = Seen.sonoma.replacing("macOS Sonoma 14.8.10 and 1 more…", with: "Safari")
        #expect(try Seen.panel(safari, "27.3.1", without: "a-4").details == nil)
    }

    /// Nothing but the name of the bar tells it there.
    @Test func inMacOS27TheBarTellsTheTime() throws {
        func progress(_ name: String? = nil, _ value: String = "0.21") throws -> (percent: Int?, note: String?)? {
            try Seen.panel((name.map { Seen.goldenGateLoads.replacing(/Downloading .* remaining/, with: $0) } ?? Seen.goldenGateLoads).replacing("0.21", with: value), "27.4").progress
        }
        #expect(try progress()?.percent == 21 && progress()?.note == "718.3 MB of 5.18 GB — About 3 minutes remaining")
        #expect(try progress("Preparing macOS 27.4 Beta…, About 30 minutes remaining")?.note == "About 30 minutes remaining")
        let begins = try progress("Downloading macOS 27.4 Beta…")
        #expect(begins?.percent == 21 && begins?.note == nil)
        // The last minute before it restarts by itself.
        let last = try #require(try progress("Installing Update…", "1"))
        #expect(last.percent == nil && last.note == nil)
        #expect(try Seen.panel(Seen.goldenGateLoads, "27.4").button == nil)
    }
}
