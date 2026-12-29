import Foundation
import Testing
@testable import ViyProtocol

/// The guest tools say these, and they run where others can change them.
@Suite struct LimitTests {
    @Test func aFrameHasAnEnd() throws {
        let r = try JSONDecoder().decode(Rect.self, from: Data(#"{"x":1e300,"y":-1e300,"width":1e19,"height":20}"#.utf8))
        #expect(Int(r.x) == 1_000_000_000 && Int(r.y) == -1_000_000_000 && Int(r.width) == 1_000_000_000 && r.height == 20)
    }

    @Test func aPlaceThatIsOnNoScreenIsRefused() throws {
        #expect(throws: (any Error).self) { try JSONDecoder().decode(InputAction.self, from: Data(#"{"action":"click","x":1e300,"y":5}"#.utf8)) }
        #expect((try? JSONDecoder().decode(InputAction.self, from: Data(#"{"action":"click","x":7,"y":5}"#.utf8))) != nil)
    }

    @Test func anEventIsCut() {
        let long = String(repeating: "\u{449}", count: 1 << 20), app = AppInfo(pid: 1, name: long, bundleID: long)
        let e = GuestEvent(.windowOpened, source: .sls, app: app, window: WindowInfo(id: "w1", app: app, title: long, frame: Rect(x: 0, y: 0, width: 9, height: 9), layer: 0), details: long).cut()
        #expect(e.app!.name.utf8.count < 1010 && e.app!.bundleID!.utf8.count < 1010 && e.window!.title!.utf8.count < 1010 && e.window!.app.name.utf8.count < 1010 && e.details!.utf8.count < 4010)
        let short = GuestEvent(.windowOpened, source: .sls, app: AppInfo(pid: 1, name: "A"), details: "x")
        #expect(short.cut() == short)
    }
}
