import Testing
import ViyProtocol
@testable import ViyTest

@Suite struct ReportTests {
    @Test(arguments: [false, true])
    func onlyASilentAgentIsAskedWhereItWaits(silent: Bool) async throws {
        let f = FakeRunner([e(0, "Window")])
        f.silent = silent
        await Report(f.vm, runner: f, record: false).end(failed: true, of: try #require(Test.current))
        let asked = f.calls.map(\.0)
        #expect(asked.contains("vm.exec_root") == silent && asked.contains("vm.elements") && asked.contains("vm.events"))
    }

    /// The picture lies beside it, and would be taken for the present.
    @Test func thatThePictureIsOldIsToldFirst() throws {
        let f = FakeRunner([]), r = Report(f.vm, runner: f, record: false)
        var s = VMStatus(name: "vm", state: .guestReady, display: Rect(x: 0, y: 0, width: 10, height: 10), screenSource: nil)
        #expect(!r.lines(s).contains { $0.contains("old") })
        s.frozen = 42.3
        #expect(r.lines(s)[1].contains("the screen is 42 s old"))
    }
}
