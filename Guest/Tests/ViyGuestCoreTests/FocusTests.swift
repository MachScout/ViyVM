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

    /// Typing goes on only in the very same element. Safari names none for a moment, and that is no move yet.
    @Test func aMomentWithoutAnAnswerIsNoMove() {
        let m = FocusMemory<Fake>(run: "r"), a = Fake("AXTextField"), b = Fake("AXTextField")
        func at(_ n: Fake?, _ window: String? = nil, app: Int32 = 1) -> String { m.token(.init(node: n, app: app, secureOwner: nil, window: window)) }
        let first = at(a), gone = at(nil, "w1")
        #expect(gone != first && at(nil, "w1") == gone && at(nil, "w2") != gone && at(a) == first)
        // Who began to type while no element was named does not go on after one was.
        #expect(at(nil, "w1") != gone)
        #expect(at(b) != first && at(a) != first)
        let again = at(a); #expect(at(nil, "w1", app: 2) != again && at(a) != again, "another application had the keyboard")
    }

    @Test func theInnermostPageCounts() throws {
        let field = Fake("AXTextField"), group = Fake("AXGroup"), frame = Fake("AXWebArea"), outer = Fake("AXWebArea"), window = Fake("AXWindow"), app = Fake("AXApplication")
        field.above = group; group.above = frame; frame.above = outer; outer.above = window; window.above = app
        #expect(try field.pageOrigin() == nil)
        outer.address = "https://good.example/login?secret=1"; #expect(try field.pageOrigin() == "https://good.example")
        frame.address = "https://evil.example:8443/x"; #expect(try field.pageOrigin() == "https://evil.example:8443")
        // A frame without an address of its own is not taken for the page around it.
        for a in ["about:blank", ""] { frame.address = a; #expect(try field.pageOrigin() == "") }
        frame.failure = .timeout; #expect(throws: AXFailure.self) { try field.pageOrigin() }
        window.above = window; frame.failure = nil; frame.address = nil; outer.address = nil; #expect(try field.pageOrigin() == "", "a circle ends")
    }

    /// It may be the frame of another site, so the page around it proves nothing.
    @Test func whatDoesNotSayWhatItIsEndsTheSearch() throws {
        func address(_ role: String?, _ a: String?) -> String? { Fake.pageAddress(role: role) { a } }
        #expect(address(nil, "https://a.example") == "" && address("AXGroup", "https://a.example") == nil && address("AXWebArea", nil) == "" && address("AXWebArea", "https://a.example") == "https://a.example")
        let field = Fake("AXTextField"), silent = Fake("AXGroup"), page = Fake("AXWebArea"); field.above = silent; silent.above = page; page.address = "https://good.example"
        silent.address = Fake.pageAddress(role: nil) { nil }; #expect(try field.pageOrigin() == "")
        silent.address = nil; silent.above = nil; #expect(try field.pageOrigin() == "", "nor does one without a parent")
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
