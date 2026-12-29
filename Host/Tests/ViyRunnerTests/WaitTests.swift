import Foundation
import Testing
import ViyCore
import ViyProtocol
import ViyNetwork
@testable import ViyRunner

private let finder = AppInfo(pid: 1, name: "Finder", bundleID: "com.apple.finder"), edit = AppInfo(pid: 2, name: "TextEdit", bundleID: "com.apple.TextEdit")

/// Most stand-ins hold no secrets.
extension WaitSource {
    func shown(_ e: ElementInfo) -> ElementInfo { e }
    func keyboard() async -> Keyboard { .us }
}

@Suite @MainActor struct WaitTests {
    @MainActor final class World: WaitSource {
        let events = EventLog(run: "r")
        var active: AppInfo?
        var windows: [WindowInfo]? = [], apps: [AppInfo] = [finder], accessibility = true, screen = ["Hello World"]
        var list = ElementList(elements: [ElementInfo(ref: "e-1", depth: 0, role: "Button", name: "Save As…", frame: Rect(x: 0, y: 0, width: 9, height: 9)), ElementInfo(ref: "e-2", depth: 0, role: "Slider", value: .int(5), frame: Rect(x: 0, y: 20, width: 9, height: 9))])
        var looks = 0, guest: [String: GuestPart] = [:]
        var net: NetworkEngine?
        var networkCursor: String? { net?.cursor }
        func network(_ c: WaitCondition, since: String) throws -> WaitFound? { try net?.lookup(to: c.host!, since: since).map { WaitFound(condition: 0, lookup: $0) } }
        func status(brief: Bool) async -> VMStatus {
            looks += 1
            var s = VMStatus(name: "vm", state: .guestReady, display: Rect(x: 0, y: 0, width: 1280, height: 800), screenSource: nil)
            s.windows = windows; s.apps = windows == nil ? nil : apps; s.activeApp = active; s.accessibility = windows == nil ? nil : accessibility; s.guest = guest
            return s
        }
        func elements(_ r: ElementsRequest) async throws -> ElementList {
            guard accessibility else { throw ViyError(.accessibilityNotGranted, "no") }
            defer { onRead() }
            return list
        }
        /// What the screen shows at each glance; the last one stays.
        var pictures: [UInt8]? = [0], acted: [ElementActionRequest] = [], onAct: (() throws -> Void)?, onRead: () -> Void = {}
        func glance() async -> (cells: [UInt8], columns: Int)? {
            guard let shade = pictures?.first else { return nil }
            if pictures!.count > 1 { pictures!.removeFirst() }
            return (Array(repeating: shade, count: 20 * 10 * 4), 20)
        }
        func act(_ r: ElementActionRequest) async throws { acted.append(r); try onAct?() }
        var onShow: (ElementInfo) -> ElementInfo = { $0 }
        func shown(_ e: ElementInfo) -> ElementInfo { onShow(e) }
        /// The pasteboard: what was lent, how it went, and for how long it was waited.
        var lent: [String] = [], waited: [Double] = [], paste = PasteResult(taken: true, restored: true), old = false
        func canPaste() throws { if old { throw ViyError(.toolsOutdated, "old") } }
        func lend(_ text: String) async throws { lent.append(text) }
        func takeBack(within: Double) async throws -> PasteResult { waited.append(within); return paste }
        var links: [String: String] = [:]
        func real(_ p: String) -> String { links.first { p.hasPrefix($0.key + "/") }.map { $0.value + p.dropFirst($0.key.count) } ?? p }
        func resolve(_ path: String) async throws -> PanelPlace {
            let p = path.hasPrefix("~/") ? "/Users/admin" + path.dropFirst() : path
            return PanelPlace(path: p, real: real(p))
        }
        /// What the guest tells about its commands; those that are not here are unknown.
        var commands: [String: CommandState] = [:]
        func command(_ r: CommandRequest) async throws -> CommandState {
            guard var s = commands[r.id] else { throw ViyError(.commandNotFound, "no \(r.id)") }
            s.found = r.text.map { s.output.contains($0) }
            return s
        }
        /// The layout at each look; the last one stays.
        var keyboards = [Keyboard.us], keyboardTakes = 0
        func keyboard() async -> Keyboard { try? await Task.sleep(for: .milliseconds(keyboardTakes)); return keyboards.count > 1 ? keyboards.removeFirst() : keyboards[0] }
        var unread: ViyError?, wasEnough: Bool?, blind: Rect?
        func texts(in region: Rect?, enough: @escaping @Sendable ([RecognizedText]) -> Bool) async throws -> [RecognizedText] {
            if let unread, blind == nil || blind == region { throw unread }
            let all = read; wasEnough = enough(all); return all
        }
        private var read: [RecognizedText] { screen.map { RecognizedText(text: $0, frame: Rect(x: 1, y: 2, width: 3, height: 4)) } }
        func open(_ title: String) { let n = (windows?.count ?? 0) + 1; windows?.append(WindowInfo(id: "w\(n)", app: edit, title: accessibility ? title : nil, frame: Rect(x: 0, y: 0, width: 9, height: 9), layer: 0)) }
        func wait(_ c: WaitCondition..., mode: WaitRequest.Mode? = nil, timeout: Double = 0.3, since: String? = nil) async throws -> WaitResult {
            try await Waiter(source: self, interval: 0.05).wait(.init(conditions: c, mode: mode, timeout: timeout, since: since))
        }
    }

    @Test func aScreenThatWasNeverReadIsNotOneWithoutTheText() async throws {
        let w = World(); w.unread = ViyError(.timeout, "busy")
        await #expect(throws: ViyError(.timeout, "busy")) { try await w.wait(.init(.text, text: "x")) }
        // Something else that came is an answer all the same.
        #expect(try await w.wait(.init(.text, text: "x"), .init(.app, app: "Finder"), mode: .any).satisfied)
        // Another part of the screen that was read says nothing about this one.
        let left = Rect(x: 0, y: 0, width: 50, height: 50)
        w.blind = left
        await #expect(throws: ViyError(.timeout, "busy")) { try await w.wait(.init(.text, text: "hello"), .init(.text, text: "x", region: left)) }
        await #expect(throws: ViyError(.timeout, "busy")) { try await w.wait(.init(.text, text: "y"), .init(.text, text: "x", region: left), mode: .any) }
        // Without the first one it is a no all the same.
        #expect(try await !w.wait(.init(.text, text: "y"), .init(.text, text: "x", region: left)).satisfied)
        w.unread = nil
        #expect(try await !w.wait(.init(.text, text: "x")).satisfied)
    }

    @Test func readingEndsWithTheLastTextThatIsWaitedFor() async throws {
        let w = World(); w.screen = ["Hello", "World"]
        #expect(try await w.wait(.init(.text, text: "hello"), .init(.text, text: "world")).satisfied && w.wasEnough == true)
        _ = try await w.wait(.init(.text, text: "hello"), .init(.text, text: "moon"), timeout: 0)
        #expect(w.wasEnough == false)
        // One of them does for `any`, and then nothing is told about what is gone: the rest was not read.
        #expect(try await w.wait(.init(.text, text: "moon"), .init(.text, text: "hello"), mode: .any, timeout: 0).found.map(\.condition) == [1] && w.wasEnough == true)
        #expect(try await w.wait(.init(.text, gone: true, text: "moon"), .init(.text, text: "hello"), mode: .any, timeout: 0).found.map(\.condition) == [1] && w.wasEnough == true)
        #expect(try await w.wait(.init(.text, gone: true, text: "moon"), .init(.text, text: "sun"), mode: .any, timeout: 0).found.map(\.condition) == [0] && w.wasEnough == false)
        // Only all of the screen can tell that something is gone.
        _ = try await w.wait(.init(.text, text: "hello"), .init(.text, gone: true, text: "world"), timeout: 0)
        #expect(w.wasEnough == false)
    }

    @Test func networkIsWaitedFor() async throws {
        let w = World()
        await #expect(throws: ViyError.self) { try await w.wait(.init(.lookup, host: "a.com")) }
        let e = NetworkEngine(); w.net = e
        let q: [UInt8] = [0, 7, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 97, 3, 99, 111, 109, 0, 0, 1, 0, 1], n = UInt8(28 + q.count)
        let f: [UInt8] = Array(repeating: 2, count: 12) + [8, 0, 0x45, 0, 0, n, 0, 0, 0, 0, 64, 17, 0, 0, 10, 0, 0, 2, 10, 0, 0, 1, 0, 9, 0, 53, 0, n - 20, 0, 0] + q
        let start = e.cursor
        f.withUnsafeBytes { e.take(.out, $0, now: 1) }
        // What was before the call does not count without a cursor.
        #expect(try await !w.wait(.init(.lookup, host: "a.com")).satisfied)
        let r = try await Waiter(source: w).wait(.init(conditions: [.init(.lookup, host: "a.com")], timeout: 0, networkSince: start))
        #expect(r.satisfied && r.found[0].lookup?.name == "a.com")
        await #expect(throws: ViyError.self) { try await w.wait(.init(.connection)) }
    }

    @Test func identifiersHaveToBeTheSame() async throws {
        let w = World(); w.open("Notes"); w.windows![0].identifier = "main"
        w.list.elements[0].identifier = "OKButton"
        #expect(try await w.wait(.init(.window, id: "main"), .init(.element, id: "OKButton"), .init(.element, role: "Button", id: "OKButton"), timeout: 0).satisfied)
        #expect(try await !w.wait(.init(.element, id: "OK"), timeout: 0).satisfied)
        #expect(try await !w.wait(.init(.window, app: "Finder", id: "main"), timeout: 0).satisfied)
        #expect(try await w.wait(.init(.window, gone: true, id: "Main"), timeout: 0).satisfied)
        // Tools that don't know identifiers must not make it look as if the window were gone.
        w.guest["session"] = GuestPart(Hello(role: .session, version: "0", capabilities: [.accessibility]))
        await #expect { try await w.wait(.init(.window, gone: true, id: "main"), timeout: 0) } throws: { ($0 as? ViyError)?.code == .toolsOutdated }
    }

    @Test func whatHoldsAlreadyIsToldAtOnce() async throws {
        let w = World(); w.open("Notes.txt")
        let r = try await w.wait(.init(.window, app: "textedit", title: "notes"), .init(.app, app: "com.apple.finder"), .init(.element, role: "button", name: "save"),
                                 .init(.element, value: "5"), .init(.text, text: "hello world"), .init(.window, gone: true, title: "Other"), timeout: 0)
        #expect(r.satisfied && r.found.map(\.condition) == [0, 1, 2, 3, 4, 5] && r.state == nil)
        #expect(r.found[0].window?.id == "w1" && r.found[2].element?.ref == "e-1" && r.found[4].frame?.x == 1)
        // All of them came from one look.
        #expect(w.looks == 1)
    }

    @Test func runningOutOfTimeIsAnAnswerWithTheState() async throws {
        let w = World(), r = try await w.wait(.init(.app, app: "Finder"), .init(.window, app: "TextEdit"))
        #expect(!r.satisfied && r.found.map(\.condition) == [0] && r.state?.name == "vm" && r.seconds >= 0.3)
    }

    @Test func waitsUntilItChanges() async throws {
        let w = World()
        async let r = w.wait(.init(.window, app: "TextEdit"), timeout: 5)
        try await Task.sleep(for: .milliseconds(120)); w.open("x")
        #expect(try await r.satisfied)
    }

    @Test func anEventBetweenTheActionAndTheWaitCounts() async throws {
        let w = World(), before = w.events.cursor
        w.events.append(GuestEvent(.windowOpened, source: .sls, window: WindowInfo(id: "w9", app: edit, title: "Doc", frame: Rect(x: 0, y: 0, width: 1, height: 1), layer: 0)))
        w.events.append(GuestEvent(.windowClosed, source: .sls, app: edit))
        let c = WaitCondition(.event, app: "TextEdit", event: .windowOpened)
        #expect(try await w.wait(c, since: before).found.first?.event?.event.window?.id == "w9")
        // Without the cursor only what comes later counts.
        #expect(try await !w.wait(c).satisfied)
        #expect(try await !w.wait(.init(.event, app: "Finder", event: .windowOpened), since: before).satisfied)
        #expect(throws: ViyError.self) { try w.events.page(.init(since: "bad")) }
        do { _ = try await w.wait(c, since: "bad"); Issue.record("bad cursor") } catch {}
    }

    @Test func eventsStayTrueWhileTheRestIsAwaited() async throws {
        let w = World()
        async let r = w.wait(.init(.event, event: .menuOpened), .init(.window, app: "TextEdit"), timeout: 5)
        try await Task.sleep(for: .milliseconds(60)); w.events.append(GuestEvent(.menuOpened, source: .ax))
        try await Task.sleep(for: .milliseconds(120)); w.open("x")
        #expect(try await r.satisfied)
    }

    @Test func inFrontIsMoreThanRunning() async throws {
        let w = World(); w.apps = [finder, edit]; w.active = finder
        #expect(try await w.wait(.init(.app, app: "TextEdit")).satisfied)
        #expect(try await !w.wait(.init(.app, active: true, app: "TextEdit")).satisfied)
        #expect(try await w.wait(.init(.app, gone: true, active: true, app: "TextEdit")).satisfied)
        w.active = edit
        #expect(try await w.wait(.init(.app, active: true, app: "TextEdit")).satisfied)
    }

    @Test func anyTakesTheFirst() async throws {
        let w = World(), r = try await w.wait(.init(.window, app: "Nope"), .init(.text, text: "WORLD"), .init(.app, app: "Finder"), mode: .any)
        #expect(r.satisfied && r.found.map(\.condition) == [1])
    }

    /// "The window with the title X is gone" would otherwise be true at once.
    @Test func whatNeedsAccessibilityFailsWithoutIt() async throws {
        let w = World(); w.accessibility = false; w.open("Secret")
        for c in [WaitCondition(.window, gone: true, title: "X"), .init(.window, title: "X"), .init(.element, name: "X"), .init(.element, gone: true, name: "X")] {
            do { _ = try await w.wait(c); Issue.record("\(c)") } catch { #expect((error as? ViyError)?.code == .accessibilityNotGranted) }
        }
        #expect(try await w.wait(.init(.window, app: "TextEdit")).satisfied)
    }

    @Test func notKnowingIsNotGone() async throws {
        let w = World(); w.windows = nil
        #expect(try await !w.wait(.init(.window, gone: true, app: "TextEdit")).satisfied)
        #expect(try await !w.wait(.init(.app, gone: true, app: "TextEdit")).satisfied)
        let v = World(); v.list.truncated = ["time"]
        #expect(try await !v.wait(.init(.element, gone: true, name: "Nothing")).satisfied)
        v.list.truncated = []
        #expect(try await v.wait(.init(.element, gone: true, name: "Nothing")).satisfied)
    }

    @Test func theScreenComesToRest() async throws {
        let w = World()
        // Nothing moves: a whole second, in case it is only late.
        let calm = try await w.wait(.init(.still), timeout: 5)
        #expect(calm.satisfied && calm.seconds >= 1)
        // It moves for a while: half a second after the last movement.
        w.pictures = (1...10).map { $0 * 20 }
        let moved = try await w.wait(.init(.still), timeout: 5)
        #expect(moved.satisfied && moved.seconds >= 0.5)
        // It never rests, or can't be seen: that is not rest.
        w.pictures = (0..<200).map { UInt8($0 % 2 * 200) }
        #expect(try await !w.wait(.init(.still), timeout: 0.8).satisfied)
        w.pictures = nil
        #expect(try await !w.wait(.init(.still), timeout: 1.2).satisfied)
    }

    @Test func restAndSomethingElse() async throws {
        let w = World()
        Task { try await Task.sleep(for: .milliseconds(1300)); w.open("x") }
        let got = try await w.wait(.init(.window, app: "TextEdit"), .init(.still), timeout: 5)
        #expect(got.satisfied && got.found.map(\.condition) == [0, 1] && got.seconds >= 1.2)
    }

    @Test func badConditionsAreRefused() async {
        let w = World()
        for c in [WaitCondition(.window), .init(.element), .init(.event), .init(.event, gone: true, event: .menuOpened), .init(.text, text: ""), .init(.app), .init(.still, gone: true), .init(.command), .init(.command, gone: true, id: "c1"), .init(.command, id: "c1", text: "")] {
            do { _ = try await w.wait(c); Issue.record("\(c)") } catch { #expect((error as? ViyError)?.code == .badRequest) }
        }
        do { _ = try await w.wait(.init(.app, app: "x"), timeout: 61); Issue.record("too long") } catch {}
    }
}

@Suite struct FirstClickTests {
    private let dock = WindowInfo(id: "w1", app: AppInfo(pid: 9, name: "Dock", bundleID: "com.apple.dock"), frame: Rect(x: 0, y: 0, width: 1280, height: 800), layer: 20)
    private func window(_ x: Double, _ y: Double, _ width: Double, _ height: Double, layer: Int) -> WindowInfo { WindowInfo(id: "w2", app: finder, frame: Rect(x: x, y: y, width: width, height: height), layer: layer) }
    private func step(_ w: [WindowInfo], _ app: AppInfo? = finder, needed: Bool = true, clicked: Bool = false, bar: Bool = false) -> FirstClick.Step {
        FirstClick.step(WindowList(windows: w, activeApp: app, accessibility: false), needed: needed, menuBar: bar, clicked: clicked, width: 1280, height: 800)
    }

    @Test func clicksOnlyAnEmptyDesktopThatNothingCovers() {
        #expect(step([dock]) == .click(x: 640, y: 480))
        #expect(step([]) == .wait && step([dock], AppInfo(pid: 3, name: "loginwindow", bundleID: "com.apple.loginwindow")) == .wait)
        #expect(step([window(0, 0, 500, 500, layer: 0), dock]) == .done)
        // Beside a widget, not on it.
        #expect(step([dock, window(600, 400, 200, 200, layer: -5)]) == .click(x: 640, y: 320))
        // The keyboard needs the click also when the menu bar is there; without the bar one click was not enough.
        #expect(step([dock], bar: true) == .click(x: 640, y: 480) && step([dock], clicked: true, bar: true) == .done && step([dock], clicked: true) == .click(x: 640, y: 480))
        // The login is not over while loginwindow covers the screen, also when Finder is already active.
        let cover = WindowInfo(id: "w3", app: AppInfo(pid: 3, name: "loginwindow", bundleID: "com.apple.loginwindow"), frame: Rect(x: 0, y: 0, width: 1280, height: 800), layer: 2006)
        #expect(step([cover, dock]) == .covered && step([cover, window(0, 0, 500, 500, layer: 0), dock], clicked: true, bar: true) == .covered)
        // The same on systems that need no click.
        #expect(step([cover, dock], needed: false) == .covered && step([dock], needed: false) == .done && step([], needed: false) == .done)
        #expect(FirstClick.needed("27.3.1") && !FirstClick.needed("13.6") && !FirstClick.needed(nil))
    }
}

@Suite @MainActor struct TransferHubTests {
    private func pair() -> (FrameSocket, FrameSocket) { var f: [Int32] = [0, 0]; socketpair(AF_UNIX, SOCK_STREAM, 0, &f); return (FrameSocket(fd: f[0]), FrameSocket(fd: f[1])) }

    @Test func theTokenFindsItsCopy() async throws {
        let hub = TransferHub()
        let text = try await hub.run(ask: { token in
            let (host, guest) = self.pair(), (stranger, other) = self.pair()
            hub.accept(stranger); try other.send([.json(Data("wrong".utf8))])
            hub.accept(host); try guest.send([.json(Data(token.utf8)), .json(Data("hello".utf8))])
            return .null
        }) { s in guard case .json(let d)? = try s.receive() else { return "" }; return String(decoding: d, as: UTF8.self) }
        #expect(text == "hello")
    }

    @Test func refusalAndSilenceEndTheWait() async {
        let hub = TransferHub()
        do { try await hub.run(ask: { _ in throw ViyError(.badRequest, "no") }) { _ in }; Issue.record("went on") } catch { #expect((error as? ViyError)?.message == "no") }
        do { try await hub.run(ask: { _ in .null }, connectTimeout: 0.1) { _ in }; Issue.record("went on") } catch { #expect((error as? ViyError)?.code == .timeout) }
    }
}
