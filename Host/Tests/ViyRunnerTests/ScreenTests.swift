import CoreGraphics
import Foundation
import ImageIO
import Testing
import ViyCore
import ViyProtocol
@testable import ViyRunner

private func picture(_ w: Int, _ h: Int, gray: CGFloat = 0.5) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(gray: gray, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    return c.makeImage()!
}

@Suite struct ScreenshotLayoutTests {
    @Test func cropsAndScales() throws {
        let l = try ScreenshotLayout(.init(region: Rect(x: 1200, y: 700.4, width: 500, height: 500), maxWidth: 40), screenWidth: 1280, screenHeight: 800)
        #expect(l.region == CGRect(x: 1200, y: 700, width: 80, height: 100))
        #expect(l.scale == 0.5 && l.width == 40 && l.height == 50)
        let png = try l.png(picture(1280, 800))
        let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(png as CFData, nil)!, 0, nil)!
        #expect(image.width == 40 && image.height == 50)
    }

    @Test func neverEnlarges() throws {
        #expect(try ScreenshotLayout(.init(maxWidth: 5000), screenWidth: 1280, screenHeight: 800).width == 1280)
    }

    @Test(arguments: [Rect(x: 1280, y: 0, width: 10, height: 10), Rect(x: 0, y: 0, width: 0, height: 5), Rect(x: 0, y: 0, width: -5, height: 5), Rect(x: .nan, y: 0, width: 1, height: 1)])
    func badRegions(r: Rect) { #expect(throws: ViyError.self) { try ScreenshotLayout(.init(region: r), screenWidth: 1280, screenHeight: 800) } }

    @Test func aRetinaScreenIsReadInPoints() throws {
        let c = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        let frame = c.makeImage()!, right = Rect(x: 50, y: 0, width: 50, height: 50)
        func size(_ r: ScreenshotRequest) throws -> [Double] { let l = try ScreenshotLayout(r, screenWidth: 100, screenHeight: 50, density: 2), p = try l.picture(frame); return [Double(p.width), Double(p.height), l.scale] }
        #expect(try size(.init()) == [100, 50, 1] && size(.init(full: true)) == [200, 100, 2] && size(.init(maxWidth: 50)) == [50, 25, 0.5] && size(.init(maxWidth: 150, full: true)) == [150, 75, 1.5])
        #expect(try size(.init(region: right)) == [50, 50, 1] && size(.init(region: right, full: true)) == [100, 100, 2])
        let red = try ScreenshotLayout(.init(region: right), screenWidth: 100, screenHeight: 50, density: 2).picture(frame), data = red.dataProvider!.data! as Data
        #expect(data[data.startIndex] > 250 && data[data.startIndex + 1] < 5)
    }
}

@MainActor private final class FakeSource: ScreenSource {
    let name: String
    var works: Bool
    init(_ name: String, works: Bool) { self.name = name; self.works = works }
    func frame() async throws -> CGImage { if works { return picture(4, 4) }; throw ViyError(.captureFailed, name) }
}

@Suite @MainActor struct ScreenCaptureTests {
    @Test func spareOnlyAfterTheGraceTime() async throws {
        let main = FakeSource("main", works: false), spare = FakeSource("spare", works: true)
        await #expect(throws: ViyError.self) { try await ScreenCapture(main: main, spare: spare).frame() }
        let late = ScreenCapture(main: main, spare: spare, grace: .zero)
        _ = try await late.frame()
        #expect(late.active == "spare")
    }

    @Test func aWorkingMainIsNotLeftForOneFailure() async throws {
        let main = FakeSource("main", works: true), spare = FakeSource("spare", works: true)
        let c = ScreenCapture(main: main, spare: spare, grace: .zero)
        _ = try await c.frame(); main.works = false
        await #expect(throws: ViyError.self) { try await c.frame() }
        #expect(c.active == "main")
    }

    @Test func timeoutEndsStuckWork() async {
        let start = ContinuousClock.now
        await #expect(throws: ViyError.self) { try await withTimeout(seconds: 0.05) { try? await Task.sleep(for: .seconds(3)); return 1 } }
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect((try? await withTimeout(seconds: 5) { 7 }) == 7)
    }
}

@Suite struct ShutDownDialogTests {
    private func t(_ s: String, _ x: Double, _ y: Double) -> RecognizedText { .init(text: s, frame: Rect(x: x, y: y, width: 60, height: 14)) }

    @Test func findsTheButtonOnlyInItsDialog() {
        let dialog = [t("Are you sure you want to shut down?", 400, 200), t("Restart", 400, 270), t("Cancel", 560, 271), t("Shut Down", 640, 270)]
        #expect(ShutDownDialog.button(in: dialog).map { [$0.x, $0.y] } == [670, 277])
        #expect(ShutDownDialog.button(in: [t("Shut Down", 640, 270), t("Restart", 100, 500), t("Cancel", 300, 500)]) == nil)
        let column = [t("Shut Down", 610, 316), t("Restart", 610, 350), t("Sleep", 610, 385), t("Cancel", 610, 418)]
        #expect(ShutDownDialog.button(in: column).map { [$0.x, $0.y] } == [640, 323])
        #expect(ShutDownDialog.button(in: [t("Restart", 610, 100), t("Shut Down", 610, 316), t("Cancel", 610, 418)]) == nil)
        #expect(ShutDownDialog.button(in: [t("Shut Down...", 640, 270), t("Restart", 400, 270), t("Cancel", 560, 270)]) == nil)
    }

    @Test func answersTheQuestionOfSetupAssistant() {
        let buttons = [t("Cancel", 545, 468), t("Shut Down", 663, 468)]
        let question = [t("Do you want to shut down", 607, 385), t("your computer?", 607, 402), t("You haven't finished setting up macOS.", 607, 428)]
        #expect(ShutDownDialog.button(in: question + buttons).map { [$0.x, $0.y] } == [693, 475])
        #expect(ShutDownDialog.button(in: buttons) == nil)
        // Its marker in viy.json has to stay then, but not after the usual question.
        #expect(ShutDownDialog.find(in: question + buttons)?.unfinished == true)
        #expect(ShutDownDialog.find(in: [t("Shut Down", 610, 316), t("Restart", 610, 350), t("Cancel", 610, 418)])?.unfinished == false)
        #expect(ShutDownDialog.button(in: [t("Do you want to shut down", 607, 700)] + buttons) == nil)
        let newer = [t("Shut down your Mac?", 530, 341), t("Continue Setup", 610, 486), t("Shut Down", 610, 520)]
        #expect(ShutDownDialog.button(in: newer).map { [$0.x, $0.y] } == [640, 527])
        #expect(ShutDownDialog.button(in: [t("Continue Setup", 300, 486), t("Shut Down", 610, 520)]) == nil)
    }

    @Test func recoveryHasAButtonAndAnItemOfTheAppleMenu() {
        let first = [t("Macintosh HD", 460, 420), t("Options", 710, 420), t("Shut Down", 563, 741), t("Restart", 663, 741)]
        #expect(ShutDownDialog.inRecovery(first).map { [$0.x, $0.y] } == [593, 748])
        let menu = [t("Startup Disk…", 34, 40), t("Restart", 34, 72), t("Shut Down", 34, 96)]
        #expect(ShutDownDialog.inRecovery(menu).map { [$0.x, $0.y] } == [64, 103])
        let icons = [t("Startup Disk...", 19, 41), t("4 Restart", 21, 77), t("• Shut Down", 21, 101)]
        #expect(ShutDownDialog.inRecovery(icons).map { [$0.x, $0.y] } == [51, 108])
        #expect(ShutDownDialog.inRecovery([t("Restart", 21, 77), t("Never Shut Down", 21, 101)]) == nil)
        #expect(ShutDownDialog.inRecovery([t("Shut Down", 563, 300), t("Restart", 100, 741)]) == nil)
    }
}
