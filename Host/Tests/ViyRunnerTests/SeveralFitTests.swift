import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

private let lulu = AppInfo(pid: 9, name: "LuLu")
private func e(_ depth: Int, _ role: String, _ name: String? = nil, value: JSONValue? = nil, at f: (Double, Double, Double, Double) = (100, 100, 40, 20), ref: String) -> ElementInfo {
    ElementInfo(ref: ref, depth: depth, role: role, name: name, value: value, actions: role == "StaticText" ? [] : ["press"], frame: Rect(x: f.0, y: f.1, width: f.2, height: f.3))
}

@Suite @MainActor struct SeveralFitTests {
    @Test func theErrorTellsTheWindowOfEach() async {
        let w = WaitTests.World()
        let a = (306.0, 376.0, 668.0, 216.0), b = (335.0, 144.0, 668.0, 216.0)
        w.list = ElementList(elements: [e(0, "Window", "LuLu Alert", at: a, ref: "r1"), e(1, "Button", "Block", at: (646, 514, 137, 34), ref: "r2"),
                                        e(0, "Window", "LuLu Alert", at: b, ref: "r3"), e(1, "Button", "Block", at: (675, 182, 137, 34), ref: "r4"),
                                        e(0, "Window", "Rules", at: (0, 0, 900, 700), ref: "r5"), e(1, "Sheet", at: (100, 100, 300, 200), ref: "r6"), e(2, "Button", "Block", ref: "r7")])
        func info(_ id: String, _ t: String, _ f: (Double, Double, Double, Double)) -> WindowInfo { WindowInfo(id: id, app: lulu, title: t, frame: Rect(x: f.0, y: f.1, width: f.2, height: f.3), layer: 101) }
        w.windows = [info("w95", "LuLu Alert", a), info("w96", "LuLu Alert", b), info("w79", "Rules", (0, 0, 900, 700))]
        do { _ = try await ElementFinder(source: w, interval: 0.02).find(.init(role: "Button", name: "Block"), within: 0.1); Issue.record("found one") } catch {
            let m = (error as? ViyError)?.message ?? ""
            #expect((error as? ViyError)?.code == .elementAmbiguous)
            #expect(m.contains("646,514 137×34 in w95 LuLu \"LuLu Alert\"") && m.contains("675,182 137×34 in w96 LuLu \"LuLu Alert\"") && m.contains("in Sheet of w79 LuLu \"Rules\""), "\(m)")
        }
    }
}
