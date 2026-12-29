import Testing
@testable import ViyProtocol

@Suite struct ScreenMapTests {
    private let display = Rect(x: 0, y: 0, width: 1000, height: 800)
    private func w(_ id: String, _ x: Double, _ y: Double, _ width: Double, _ height: Double, layer: Int = 0, app: String = "a") -> WindowInfo {
        WindowInfo(id: id, app: AppInfo(pid: 1, name: app, bundleID: app), frame: Rect(x: x, y: y, width: width, height: height), layer: layer)
    }
    private func map(_ l: [WindowInfo], clear: Set<String> = []) -> [String: WindowInfo] { Dictionary(uniqueKeysWithValues: ScreenMap.fill(l, on: display, clear: clear).map { ($0.id, $0) }) }

    @Test func coveredHalfCoveredAndFree() {
        let m = map([w("front", 0, 0, 500, 800), w("half", 250, 100, 500, 100), w("under", 10, 10, 100, 100), w("free", 800, 0, 200, 800)])
        #expect(m["front"]?.share == 1 && m["free"]?.share == 1)
        #expect(m["half"]?.share == 0.5 && m["half"]?.visible == Rect(x: 500, y: 100, width: 250, height: 100))
        #expect(m["under"]?.share == 0 && m["under"]?.visible == nil && m["under"]?.isVisible == false)
    }

    @Test func twoWindowsCoverTogether() {
        let m = map([w("a", 0, 0, 500, 800), w("b", 500, 0, 500, 800), w("c", 100, 100, 800, 600)])
        #expect(m["c"]?.share == 0)
        // A hole in the middle leaves a ring, whose rectangle is the window.
        let ring = map([w("a", 400, 300, 200, 200), w("c", 0, 0, 1000, 800)])
        #expect(ring["c"]?.visible == display && ring["c"]?.share == 0.95)
    }

    @Test func clearWindowsHideNothing() {
        let m = map([w("dock", 0, 0, 1000, 800, layer: 20, app: "com.apple.dock"), w("ghost", 0, 0, 900, 800), w("x", 0, 0, 100, 100)], clear: ["ghost"])
        #expect(m["dock"]?.overlay == true && m["x"]?.share == 1 && m["dock"]?.isFloating == false)
        let login = map([w("login", 0, 0, 1000, 800, layer: 2006, app: "com.apple.loginwindow"), w("x", 0, 0, 100, 100)])
        #expect(login["login"]?.overlay == nil && login["x"]?.share == 0)
    }

    @Test func outsideTheScreen() {
        let m = map([w("part", 900, 0, 200, 100), w("out", 2000, 0, 10, 10)])
        #expect(m["part"]?.share == 0.5 && m["out"]?.share == 0)
    }

    @Test func floating() {
        #expect(w("menu", 10, 24, 200, 300, layer: 101).isFloating && !w("clock", 900, 0, 100, 24, layer: 25).isFloating && !w("plain", 0, 0, 9, 9).isFloating)
    }

    @Test func piecesAddUp() {
        for _ in 0..<200 {
            func r() -> Rect { Rect(x: .random(in: 0..<50).rounded(), y: .random(in: 0..<50).rounded(), width: .random(in: 1..<50).rounded(), height: .random(in: 1..<50).rounded()) }
            let a = r(), b = r(), left = a.minus(b)
            #expect(left.reduce(0) { $0 + $1.area } == a.area - (a.intersection(b)?.area ?? 0) && left.allSatisfy { $0.intersection(b) == nil })
        }
    }
}
