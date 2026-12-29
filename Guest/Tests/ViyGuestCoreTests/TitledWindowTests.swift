import Testing
import ViyProtocol
@testable import ViyGuestCore

@Suite struct TitledWindowTests {
    private func w(_ layer: Int, _ app: String? = "com.example.lulu", y: Double = 100, height: Double = 300) -> WindowInfo {
        WindowInfo(id: "w1", app: AppInfo(pid: 1, name: "A", bundleID: app), frame: Rect(x: 0, y: y, width: 300, height: height), layer: layer)
    }

    @Test func modalPanelsAndAlertsHaveTitles() {
        #expect([0, 3, 8, 101].allSatisfy { w($0).mayHaveTitle } && w(8, nil).mayHaveTitle && w(0, "com.apple.dock").mayHaveTitle)
    }

    @Test func theMenuBarIsNotAsked() {
        #expect(!w(25, y: 0, height: 24).mayHaveTitle && !w(24, y: 0, height: 24).mayHaveTitle && !w(-2_147_483_603).mayHaveTitle)
        #expect(!w(20, "com.apple.dock").mayHaveTitle && !w(25, "com.apple.controlcenter").mayHaveTitle && !w(18, "com.apple.notificationcenterui").mayHaveTitle)
        var clear = w(8); clear.overlay = true
        #expect(!clear.mayHaveTitle)
    }
}
