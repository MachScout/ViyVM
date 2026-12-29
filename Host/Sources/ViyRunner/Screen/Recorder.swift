import AVFoundation
import CoreImage
import Foundation
import ViyProtocol

/// Writes the VM's screen into a film on this Mac. It reads the same surface as screenshots do, so the window may be hidden.
@MainActor final class Recorder {
    let url: URL
    private let writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let size: CGSize, pace: Duration, limit: Double
    /// Time of the first picture, where the film begins. An empty stretch before it could not be played.
    private var began: ContinuousClock.Instant?
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var frames = 0, last = CMTime.negativeInfinity
    private var work: Task<Void, Never>?
    private var ending: Task<RecordingInfo, any Error>?
    var seconds: Double { began.map { $0.duration(to: .now) / .seconds(1) } ?? 0 }
    var info: RecordingInfo { RecordingInfo(path: url.path, seconds: (seconds * 10).rounded() / 10, frames: frames) }

    static let defaultFPS = 30, defaultLimit = 3600.0

    /// Where the film goes. A file that is there is never touched.
    static func file(_ r: RecordingRequest, vm: String, home: URL, now: Date = Date()) throws -> URL {
        let url: URL
        if let path = r.path {
            guard path.hasPrefix("/") else { throw ViyError(.badRequest, "path must be a whole path on this Mac.") }
            url = URL(filePath: path)
            guard ["mov", "mp4"].contains(url.pathExtension.lowercased()) else { throw ViyError(.badRequest, "The recording has to end in .mov or .mp4.") }
            guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) else { throw ViyError(.badRequest, "There is no folder \(url.deletingLastPathComponent().path).") }
        } else {
            let folder = home.appending(path: "recordings"), f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            url = folder.appending(path: "\(vm) \(f.string(from: now)).mov")
        }
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ViyError(.badRequest, "\(url.path) exists already.", hint: "Give another name.") }
        return url
    }

    init(_ url: URL, width: Int, height: Int, fps: Int = defaultFPS, maxSeconds: Double = defaultLimit) throws {
        guard (1...60).contains(fps) else { throw ViyError(.badRequest, "fps must be 1 to 60.") }
        guard (1...6 * 3600).contains(maxSeconds) else { throw ViyError(.badRequest, "maxSeconds must be 1 to 21600.") }
        self.url = url; size = CGSize(width: width, height: height); pace = .seconds(1.0 / Double(fps)); limit = maxSeconds
        writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov)
        // What is written so far can be played even if this process dies.
        writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            // Frames come at uneven times. When the encoder also puts them in another order, a film written in fragments breaks with -16341 (29 of 40 in a trial, none without).
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000, AVVideoMaxKeyFrameIntervalDurationKey: 2, AVVideoAllowFrameReorderingKey: false],
        ])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ])
        writer.add(input)
        guard writer.startWriting() else { throw ViyError(.captureFailed, "Can't write \(url.path): \(writer.error?.localizedDescription ?? "?")") }
    }

    var hasBegun: Bool { began != nil }
    /// Writing broke, also before the first picture.
    var failed: Bool { writer.status == .failed }

    /// Returns with the first picture in the film, or false when none came in this time; it may still come.
    func begun(within limit: Double) async -> Bool {
        let clock = Task { try await Task.sleep(for: .seconds(limit)); wake() }
        if began == nil, writer.status == .writing { await withCheckedContinuation { waiting.append($0) } }
        clock.cancel()
        return began != nil
    }
    private func wake() { let w = waiting; waiting = []; w.forEach { $0.resume() } }

    private var onBegin: () -> Void = {}

    /// `picture` gives the screen now, or nil while there is nothing. `began` is called with the first picture in the film, `over` when the time is up or writing fails.
    func start(_ picture: @escaping @MainActor () async -> CIImage?, began: @escaping @MainActor () -> Void = {}, over: @escaping @MainActor () -> Void) {
        onBegin = began
        work = Task { [weak self] in
            var next = ContinuousClock.now
            while !Task.isCancelled, let self {
                if let p = await picture(), !Task.isCancelled { add(p) }
                if seconds >= limit || failed { over(); return }
                next = max(next + pace, .now)
                try? await Task.sleep(until: next, clock: .continuous)
            }
        }
    }

    /// `at` only for tests: seconds from the first picture.
    func add(_ picture: CIImage, at: Double? = nil) {
        guard input.isReadyForMoreMediaData, picture.extent.size == size, let pool = adaptor.pixelBufferPool else { return }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return }
        // A copy: the guest goes on drawing into its surface.
        context.render(picture, to: buffer)
        if began == nil { began = .now; writer.startSession(atSourceTime: .zero); onBegin(); wake() }
        let time = CMTime(seconds: at ?? seconds, preferredTimescale: 600)
        if time > last, adaptor.append(buffer, withPresentationTime: time) { frames += 1; last = time }
    }

    /// With the codes: the words alone are often only "could not be completed".
    private static func told(_ error: any Error) -> String {
        var out = "", next: NSError? = error as NSError
        while let e = next { out += (out.isEmpty ? "\(e.localizedDescription) " : " ← ") + "\(e.domain) \(e.code)"; next = e.userInfo[NSUnderlyingErrorKey] as? NSError }
        return out
    }

    func finish() async throws -> RecordingInfo {
        if let ending { return try await ending.value }
        let job = Task { [self] in
            work?.cancel(); wake()
            var out = info
            guard began != nil else {
                let failed = failed, why = failed ? "The recording failed: \(writer.error.map(Self.told) ?? "?")." : "The VM showed no picture while it was being recorded, so there is no film."
                writer.cancelWriting()
                throw ViyError(.captureFailed, why, hint: failed ? nil : "A VM draws its first picture 10 to 25 seconds after its start. Look at a screenshot.")
            }
            input.markAsFinished()
            // The last picture stays for as long as it was on the screen.
            if frames > 0 { writer.endSession(atSourceTime: max(CMTime(seconds: seconds, preferredTimescale: 600), last)) }
            await writer.finishWriting()
            guard writer.status == .completed, frames > 0 else {
                throw ViyError(.captureFailed, "The recording failed: \(writer.error.map(Self.told) ?? "there was no picture").")
            }
            out.bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
            return out
        }
        ending = job
        return try await job.value
    }
}
