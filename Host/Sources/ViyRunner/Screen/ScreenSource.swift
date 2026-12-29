import AppKit
import CoreImage
import IOSurface
import ScreenCaptureKit
import Virtualization
import ViyProtocol

@MainActor protocol ScreenSource {
    var name: String { get }
    func frame() async throws -> CGImage
}

/// Reads the surface that the VM's view shows. Fast, and works with the host locked and its display asleep,
/// but depends on how the view is built: some layer below it has an IOSurface as contents, as long as HDR is off.
@MainActor final class LayerScreenSource: ScreenSource {
    let name = "layer"
    private let view: NSView
    private let context = CIContext()
    init(view: NSView) { self.view = view }

    func frame() async throws -> CGImage {
        guard let s = surface() else { throw ViyError(.captureFailed, "The VM has not drawn anything yet.", hint: "Try again in a few seconds.") }
        let image = CIImage(ioSurface: s)
        guard let frame = context.createCGImage(image, from: image.extent) else { throw ViyError(.captureFailed, "The VM's screen can't be read.") }
        return frame
    }

    func surface() -> IOSurface? {
        var layers = view.subviews.compactMap(\.layer) + [view.layer].compactMap { $0 }
        while let layer = layers.popLast() {
            layers += layer.sublayers ?? []
            guard let contents = layer.contents, CFGetTypeID(contents as CFTypeRef) == IOSurfaceGetTypeID() else { continue }
            return unsafeDowncast(contents as AnyObject, to: IOSurface.self)
        }
        return nil
    }
}

/// Captures our own window, which needs no Screen Recording permission. Fails with the host's display asleep.
@MainActor final class WindowScreenSource: ScreenSource {
    let name = "window"
    private let window: NSWindow, view: NSView
    private let width, height: Int
    init(window: NSWindow, view: NSView, width: Int, height: Int) { self.window = window; self.view = view; self.width = width; self.height = height }

    func frame() async throws -> CGImage {
        let number = CGWindowID(window.windowNumber), width = width, height = height
        // Only the guest's screen, from the window's top left.
        let part = view.convert(view.bounds, to: nil)
        let guest = CGRect(x: part.minX, y: window.frame.height - part.maxY, width: part.width, height: part.height)
        return try await withTimeout(seconds: 4) {
            let shareable = try await SCShareableContent.currentProcess
            guard let w = shareable.windows.first(where: { $0.windowID == number }) else { throw ViyError(.captureFailed, "The VM's window can't be captured.") }
            let c = SCStreamConfiguration()
            c.sourceRect = guest; c.width = width; c.height = height; c.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: c)
        }
    }
}

/// Waits for the work or the time, whichever comes first, even if the work ignores cancellation.
func withTimeout<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let (results, out) = AsyncThrowingStream<T, any Error>.makeStream()
    let job = Task { do { out.yield(try await work()) } catch { out.finish(throwing: error) } }
    let clock = Task { try await Task.sleep(for: .seconds(seconds)); out.finish(throwing: ViyError(.captureFailed, "No answer in \(seconds) seconds.")) }
    defer { job.cancel(); clock.cancel() }
    for try await r in results { return r }
    throw CancellationError()
}

/// Uses the first source, and moves to the second for good if the first gives nothing long after the start.
@MainActor final class ScreenCapture {
    private let main, spare: any ScreenSource
    private let grace: Duration
    private let started = ContinuousClock.now
    private var gotMain = false
    private(set) var active: String?

    init(main: any ScreenSource, spare: any ScreenSource, grace: Duration = .seconds(20)) { self.main = main; self.spare = spare; self.grace = grace }

    /// Tells one picture from the next. Nil when there is none, or when only the spare source works.
    var mark: PictureWatch.Mark? {
        guard active != spare.name else { return nil }
        return (main as? LayerScreenSource)?.surface().map { .init(surface: IOSurfaceGetID($0), seed: IOSurfaceGetSeed($0)) }
    }

    /// For recordings: without a detour over the processor where that is possible.
    func picture() async -> CIImage? {
        if active != spare.name, let s = (main as? LayerScreenSource)?.surface() { return CIImage(ioSurface: s) }
        return (try? await frame()).map { CIImage(cgImage: $0) }
    }

    private let small = CIContext(options: [.cacheIntermediates: false])
    /// The screen shrunk to a few cells, for telling whether it changes.
    func cells(_ columns: Int, _ rows: Int) async -> [UInt8]? { await picture().flatMap { Self.cells(of: $0, columns, rows, small) } }

    /// Four bytes for each cell, from the top left.
    nonisolated static func cells(of image: CIImage, _ columns: Int, _ rows: Int, _ small: CIContext) -> [UInt8]? {
        let e = image.extent
        guard e.width > 0, e.height > 0 else { return nil }
        let scaled = image.transformed(by: CGAffineTransform(scaleX: Double(columns) / e.width, y: Double(rows) / e.height), highQualityDownsample: true)
        var out = [UInt8](repeating: 0, count: columns * rows * 4)
        out.withUnsafeMutableBytes { small.render(scaled, toBitmap: $0.baseAddress!, rowBytes: columns * 4, bounds: CGRect(x: 0, y: 0, width: columns, height: rows), format: .RGBA8, colorSpace: nil) }
        return out
    }

    func frame() async throws -> CGImage {
        if active == spare.name { return try await spare.frame() }
        do {
            let f = try await main.frame()
            gotMain = true; active = main.name
            return f
        } catch {
            // Before the guest draws there is nothing to read; that says nothing about the source.
            guard !gotMain, ContinuousClock.now - started > grace else { throw error }
            let f = try await spare.frame()
            active = spare.name
            return f
        }
    }
}
