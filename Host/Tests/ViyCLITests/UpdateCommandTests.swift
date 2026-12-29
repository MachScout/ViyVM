import ArgumentParser
import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner
@testable import viy

@Suite struct UpdateCommandTests {
    private func channel(_ words: String...) throws -> UpdateChannelRequest { try #require(try Viy.parseAsRoot(["update", "channel", "vm"] + words) as? UpdateCommand.Channel).request() }

    @Test func wordsBecomeARequest() throws {
        #expect(try channel("beta") == .init(channel: .beta) && channel("beta", "--macos", "27") == .init(channel: .beta, macos: 27) && channel("release") == .init(channel: .release))
        #expect(try channel("beta", "--audience", "a", "--catalog", "b") == .init(channel: .own, audience: "a", catalog: "b"))
        #expect(throws: ViyError.self) { try channel("own") }
        #expect(throws: ViyError.self) { try channel("public") }
        let install = try #require(try Viy.parseAsRoot(["update", "install", "vm", "--macos", "27", "--accept-license"]) as? UpdateCommand.Install)
        #expect(install.request() == .init(macos: 27, acceptLicense: true))
        #expect((try Viy.parseAsRoot(["update", "install", "vm"]) as? UpdateCommand.Install)?.request().acceptLicense == false)
        #expect(Viy.helpMessage().contains("update "))
    }

    @Test func eachPhaseAndEachTenthIsALine() {
        func p(_ phase: UpdateProgress.Phase, _ percent: Int?, _ seconds: Double = 0) -> UpdateProgress { .init(phase: phase, from: MacBuild(version: "26.4"), offer: MacOffer(label: "", title: "", version: "27.4", beta: true), percent: percent, seconds: seconds) }
        #expect(UpdateCommand.isNews(p(.settings, nil), after: nil) && UpdateCommand.isNews(p(.downloading, nil), after: p(.settings, nil)) && UpdateCommand.isNews(p(.downloading, 30), after: p(.downloading, 29)))
        #expect(!UpdateCommand.isNews(p(.downloading, 38), after: p(.downloading, 31)) && !UpdateCommand.isNews(p(.downloading, nil), after: p(.downloading, 31)))
        // Silence would look like the end.
        #expect(UpdateCommand.isNews(p(.downloading, 98, 700), after: p(.downloading, 98, 400)) && !UpdateCommand.isNews(p(.restarting, nil, 699), after: p(.restarting, nil, 400)))
    }

    /// It takes up to some hours, and a script or an agent reads a file or a pipe.
    @Test func theProgressIsWrittenAtOnce() throws {
        let t = try TwoMacs(), vm = try t.add(.vms, "a"), lock = try t.far.home.lockForRunning(vm)
        let server = try t.serve("a") { r, _ in
            let asked: UpdateProgressRequest = try r.params.decode()
            if asked.since != nil { try await Task.sleep(for: .seconds(100)) }
            return Reply(try JSONValue(encoding: UpdateProgress(phase: .downloading, from: MacBuild(version: "27.3.1"), offer: MacOffer(label: "", title: "macOS 27.4 Beta", version: "27.4", beta: true), percent: 7)))
        }
        defer { server.close(); withExtendedLifetime(lock) {} }
        let (viy, out, _) = try t.start(["update", "wait", "a"], ["VIY_HOME": t.far.home.url.path])
        defer { kill(viy.processIdentifier, SIGKILL) }
        for _ in 0..<200 where try Data(contentsOf: out).isEmpty { usleep(50_000) }
        #expect(try String(contentsOf: out, encoding: .utf8).contains("macOS 27.4 Beta: downloading and preparing, 7 %") && viy.isRunning)
    }
}
