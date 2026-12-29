import AVFoundation
import CoreImage
import Foundation
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

@Suite struct ChangesTests {
    private static let app = AppInfo(pid: 1, name: "Edit"), other = AppInfo(pid: 2, name: "Other")
    private func w(_ id: String, title: String? = nil, x: Double = 0, share: Double = 1, focused: Bool = false, layer: Int = 0, app: AppInfo = app) -> WindowInfo {
        var w = WindowInfo(id: id, app: app, title: title, frame: Rect(x: x, y: 0, width: 100, height: 100), layer: layer, focused: focused)
        w.share = share; return w
    }
    private func e(_ ref: String, _ role: String = "Button", _ name: String? = nil, value: JSONValue? = nil, x: Double = 0, states: [String] = []) -> ElementInfo {
        ElementInfo(ref: ref, depth: 1, role: role, name: name, value: value, states: states, frame: Rect(x: x, y: 0, width: 10, height: 10))
    }
    private func look(_ windows: [WindowInfo], _ parts: [(WindowInfo, [ElementInfo])] = [], active: AppInfo? = app) -> Look {
        var lists = parts.map { ElementList(elements: $0.1, app: $0.0.app, window: $0.0) }
        var main = lists.isEmpty ? nil : lists.removeFirst()
        if !lists.isEmpty { main?.floating = lists }
        return Look(WindowList(windows: windows, activeApp: active, accessibility: true), main)
    }

    @Test func theSameScreenGivesNothing() {
        let a = look([w("w1", title: "A", focused: true)], [(w("w1"), [e("1")])])
        #expect(a.changes(from: a).isEmpty && a.changes(from: a).lines == ["nothing changed"])
        let first = a.changes(from: nil)
        #expect(first.first && !first.isEmpty && first.contents[0].new && first.windows.count == 1)
    }

    @Test func oneWindowInsteadOfAnother() {
        let old = look([w("w1", title: "A", focused: true)]), new = look([w("w2", title: "B", focused: true, app: Self.other)], [(w("w2", title: "B", app: Self.other), [e("9", "Window", "B")])], active: Self.other)
        let c = new.changes(from: old)
        #expect(c.windows.map(\.kind) == [.appeared, .gone] && c.previousApp == Self.app && c.focused?.id == "w2" && c.previousFocused?.id == "w1")
        let text = c.lines.joined(separator: "\n")
        for part in ["active: Edit → Other", "focus: w1 Edit \"A\" → w2 Other \"B\"", "appeared: w2", "gone: w1", "contents of w2 Other \"B\":"] { #expect(text.contains(part), "\(part) in \(text)") }
    }

    @Test func windowsMoveAreRetitledAndCovered() {
        let c = look([w("w1", title: "B", x: 5), w("w2", share: 0), w("w3")]).changes(from: look([w("w1", title: "A"), w("w2"), w("w3", share: 0)]))
        #expect(c.windows.map(\.kind) == [.moved, .retitled, .covered, .uncovered] && c.windows[0].from?.x == 0 && c.windows[1].oldTitle == "A")
        // A title that could not be read this time is no news; nor is the clock.
        #expect(look([w("w1")]).changes(from: look([w("w1", title: "A")])).isEmpty)
        #expect(look([w("w1")]).changes(from: look([w("w1"), { var c = w("c", layer: 25); c.frame.height = 24; return c }()])).isEmpty)
    }

    @Test func elementsAreCompared() {
        let win = w("w1")
        let old = look([win], [(win, [e("1", name("Save")), e("2", "TextField", "Name", value: .string("a"), x: 20), e("3", "Button", "Old", x: 40), e("4", "Button", "Play", x: 60), e("5", "Button", "Far", x: 80)])])
        let new = look([win], [(win, [e("1", name("Save")), e("2", "TextField", "Name", value: .string("ab"), x: 20), e("6", "CheckBox", "New", x: 40), e("7", "Button", "Pause", x: 60), e("5", "Button", "Far", x: 90)])])
        let c = new.changes(from: old).contents[0]
        #expect(!c.new && c.added.map(\.ref) == ["6"] && c.removed.map(\.ref) == ["3"] && c.moved == 1)
        #expect(c.changed.map { "\($0.before.ref) \($0.after.ref)" } == ["2 2", "4 7"])
        let text = new.changes(from: old).lines.joined(separator: "\n")
        #expect(text.contains("= \"ab\"") && text.contains("was = \"a\"") && text.contains("was 4 named \"Play\"") && text.contains("+ 6\t") && text.contains("- 3\t") && text.contains("1 elements only moved"))
    }
    private func name(_ s: String) -> String { s }

    @Test func anIncompleteListProvesNothingGone() {
        let win = w("w1")
        var list = ElementList(elements: [e("1")], window: win); list.truncated = ["time"]
        let new = Look(WindowList(windows: [win], activeApp: Self.app, accessibility: true), list)
        #expect(new.changes(from: look([win], [(win, [e("1"), e("2", "Button", "B", x: 9)])])).isEmpty)
    }

    @Test func aWindowThatComesBackIsComparedWithWhatWasSeen() {
        let a = w("w1"), b = w("w2")
        let first = look([a, b], [(a, [e("1", "Button", "A")])]), second = look([b, a], [(b, [e("2", "Button", "B")])]).remembering(first)
        #expect(second.parts.map(\.key) == ["w2", "w1"])
        #expect(look([a, b], [(a, [e("1", "Button", "A")])]).changes(from: second).contents.isEmpty)
        #expect(look([b], [(b, [e("2", "Button", "B")])]).remembering(second).parts.map(\.key) == ["w2"])
    }

    @Test func aMenuAboveTheWindowIsAPartOfItsOwn() {
        let win = w("w1"), menu = w("m", layer: 101)
        let c = look([menu, win], [(win, [e("1")]), (menu, [e("2", "Menu"), e("3", "MenuItem", "Copy")])]).changes(from: look([win], [(win, [e("1")])]))
        #expect(c.contents.count == 1 && c.contents[0].new && c.contents[0].window?.id == "m" && c.contents[0].added.count == 2)
    }

    @Test func longListsAreCut() {
        let win = w("w1"), c = look([win], [(win, (0..<50).map { e("\($0)") })]).changes(from: nil)
        #expect(c.lines(limit: 10).last == "… 40 more")
    }

    @MainActor @Test func observersAreForgottenOldestFirst() {
        let o = Observers(), l = look([])
        for i in 0..<17 { o.set(l, for: "\(i)") }
        #expect(o["0"] == nil && o["1"] != nil && o["16"] != nil)
    }
}

@Suite @MainActor struct RecorderTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "viy-rec-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    @Test(.enabled(if: Encoder.works, Encoder.missing)) func aFilmCanBeReadBack() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.mov"), r = try Recorder(url, width: 320, height: 200, fps: 30)
        // The first picture comes late, as from a VM that has not drawn yet.
        let late = ContinuousClock.now + .milliseconds(300)
        r.start({ .now < late ? nil : CIImage(color: r.seconds < 0.5 ? .red : .blue).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 200)) }, over: {})
        #expect(await r.begun(within: 5))
        try await Task.sleep(for: .seconds(1))
        let info = try await r.finish()
        #expect(info.frames > 10 && info.seconds >= 1 && (info.bytes ?? 0) > 0)
        let asset = AVURLAsset(url: url), length = try await asset.load(.duration).seconds
        #expect(abs(length - info.seconds) < 0.3)
        let g = AVAssetImageGenerator(asset: asset); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        for (t, red) in [(0.0, true), (0.2, true), (0.85, false)] {
            let (image, _) = try await g.image(at: CMTime(seconds: t, preferredTimescale: 600))
            var p = [UInt8](repeating: 0, count: 4)
            let c = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            #expect(image.width == 320 && (p[0] > p[2]) == red, "\(t): \(p)")
        }
        // Ending twice gives the same answer.
        #expect(try await r.finish() == info)
    }

    @Test func withoutAPictureThereIsNoFilm() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "n.mov"), r = try Recorder(url, width: 64, height: 64)
        r.start({ nil }, over: {})
        #expect(await !r.begun(within: 0.2))
        await #expect(throws: ViyError.self) { try await r.finish() }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test(.enabled(if: Encoder.works, Encoder.missing)) func itEndsByItself() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let r = try Recorder(folder.appending(path: "b.mp4"), width: 64, height: 64, fps: 10, maxSeconds: 1)
        await withCheckedContinuation { c in r.start({ CIImage(color: .green).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64)) }, over: { c.resume() }) }
        #expect(try await r.finish().seconds < 1.5)
    }

    @Test func fileNames() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let own = try Recorder.file(.init(), vm: "demo", home: folder)
        #expect(own.path.hasPrefix(folder.appending(path: "recordings/demo ").path) && own.pathExtension == "mov")
        try Data().write(to: folder.appending(path: "there.mov"))
        for bad in ["a.mov", folder.path + "/x.txt", folder.path + "/none/x.mov", folder.path + "/there.mov"] { #expect(throws: ViyError.self) { try Recorder.file(.init(path: bad), vm: "v", home: folder) } }
        #expect(throws: ViyError.self) { try Recorder(folder.appending(path: "c.mov"), width: 64, height: 64, fps: 0) }
    }
}
