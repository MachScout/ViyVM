import Testing
import ViyProtocol
@testable import ViyTest

@Suite struct MenuBarIconTests {
    private func element(_ role: String) -> ElementInfo { ElementInfo(ref: "e-1", depth: 0, role: role, frame: Rect(x: 1000, y: 3, width: 24, height: 24)) }

    @Test func anIconInTheMenuBarHasNoWindowAndCanBeClicked() {
        #expect(Element.cover(at: (1012, 15), .init(info: element("MenuBarItem"), around: [element("MenuBar")]), []) == nil)
        #expect(Element.cover(at: (1012, 15), .init(info: element("Button"), around: [element("Window")]), [])?.contains("there is no window") == true)
    }
}
