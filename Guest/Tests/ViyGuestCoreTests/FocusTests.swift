import Foundation
import Testing
import ViyProtocol
@testable import ViyGuestCore

@Suite struct SecureInputTests {
    private let user: [String: Any] = ["kCGSSessionOnConsoleKey": true, "kCGSessionLoginDoneKey": true, "kCGSSessionUserNameKey": "admin", "kCGSSessionUserIDKey": 501]

    @Test func readsTheOwnerWithAndWithoutAUser() {
        #expect(SecureInput.parse([user]) == SecureInput(pid: nil, loggedIn: true))
        #expect(SecureInput.parse([user.merging(["kCGSSessionSecureInputPID": 531]) { a, _ in a }]) == SecureInput(pid: 531, loggedIn: true))
        // The login screen: a session without a user.
        #expect(SecureInput.parse([["kCGSSessionOnConsoleKey": true, "kCGSSessionSecureInputPID": 146]]) == SecureInput(pid: 146, loggedIn: false))
        #expect(SecureInput.parse([]) == SecureInput(pid: nil, loggedIn: false))
        // Another user in the background does not count.
        #expect(SecureInput.parse([user.merging(["kCGSSessionOnConsoleKey": false, "kCGSSessionSecureInputPID": 9]) { _, b in b }]).pid == nil)
    }

    @Test func namesTheOwnerByItsBundle() {
        let a = SecureInput.owner(7, path: "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow")
        #expect(a == AppInfo(pid: 7, name: "loginwindow", bundleID: "com.apple.loginwindow"))
        #expect(SecureInput.owner(8, path: "/usr/bin/tool") == AppInfo(pid: 8, name: "tool"))
        #expect(SecureInput.owner(9, path: "").name == "?")
    }
}

@Suite struct SystemProgramTests {
    private func seen(_ name: String, _ id: String?, _ path: String) -> AppInfo { .seen(pid: 5, name: name, bundleID: id) { _ in path } }

    /// Passwords are typed into windows of these, and any program can take such a name.
    @Test func onlyMacOSIsTakenForMacOS() {
        let real = "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"
        #expect(seen("loginwindow", "com.apple.loginwindow", real) == AppInfo(pid: 5, name: "loginwindow", bundleID: "com.apple.loginwindow"))
        for path in ["/Applications/x.app/Contents/MacOS/x", "", "/System/Volumes/Data/Users/a/loginwindow", "/Systems/x"] {
            for (n, id) in [("loginwindow", nil), ("x", "com.apple.loginwindow"), ("SecurityAgent", "com.example.x"), ("x", "COM.APPLE.systempreferences")] as [(String, String?)] {
                let a = seen(n, id, path); #expect(a.bundleID == nil && a.name == n + " (not of macOS)", "\(n) \(path)")
            }
        }
        #expect(seen("Safari", "com.apple.Safari", "") == AppInfo(pid: 5, name: "Safari", bundleID: "com.apple.Safari"))
        #expect(SecureInput.owner(8, path: "/tmp/loginwindow").name != "loginwindow")
        #expect(!SystemPrograms.isWindowServer(getpid(), name: "Window Server"))
    }
}

@Suite struct FocusTests {
    @Test func theTokenChangesWithEverythingThatMatters() {
        let m = FocusMemory<Fake>(run: "r"), a = Fake("AXTextField"), b = Fake("AXTextField")
        let first = m.token(.init(node: a, app: 1, secureOwner: nil))
        #expect(m.token(.init(node: a, app: 1, secureOwner: nil)) == first)
        var seen = [first]
        for p in [FocusMemory<Fake>.Place(node: b, app: 1, secureOwner: nil), .init(node: b, app: 1, secureOwner: 1), .init(node: b, app: 2, secureOwner: 1),
                  .init(node: nil, app: 2, secureOwner: 1, window: "w1"), .init(node: nil, app: 2, secureOwner: 1, window: "w2"), .init(node: a, app: 1, secureOwner: nil)] {
            let t = m.token(p); #expect(!seen.contains(t)); seen.append(t)
        }
    }

    @Test func aFieldIsDescribedWithoutItsValue() throws {
        let f = Fake("AXTextField", "Mail", value: .string("me@example.com")); f.settable = true
        #expect(try f.fieldInfo() == .init(role: "TextField", name: "Mail", editable: true, secure: false))
        let p = Fake("AXTextField", nil, value: .string("hunter2")); p.f.subrole = "AXSecureTextField"; p.labelText = "PIN"
        #expect(try p.fieldInfo() == .init(role: "TextField", name: "PIN", editable: true, secure: true))
        #expect(try Fake("AXTextArea").fieldInfo().editable == false)
        let button = Fake("AXButton", "OK"); button.settable = true
        #expect(try button.fieldInfo() == .init(role: "Button", name: "OK", editable: false, secure: false))
        f.f.enabled = false
        #expect(try f.fieldInfo().editable == false)
        #expect(f.valueReads == 0 && p.valueReads == 0)
    }
}

@Suite struct FrontWindowTests {
    private func window(_ id: String, _ x: Double, _ y: Double, _ width: Double, _ height: Double) -> WindowInfo {
        WindowInfo(id: id, app: AppInfo(pid: 1, name: "Safari"), frame: Rect(x: x, y: y, width: width, height: height), layer: 0)
    }

    @Test func hintsInsideAWindowDoNotCount() {
        let page = window("w1", 20, 25, 1240, 706), other = window("w2", 0, 0, 1280, 700), twin = window("w3", 20, 25, 1240, 706)
        #expect(FrontWindow.of([window("w9", 111, 203, 171, 36), page]) == "w1")
        #expect(FrontWindow.of([other, page]) == "w2" && FrontWindow.of([page, other]) == "w1" && FrontWindow.of([twin, page]) == "w3")
        #expect(FrontWindow.of([]) == nil)
    }
}
