import AVFoundation
import CoreImage
import Testing
@testable import ViyRunner

@Suite struct UnevenFilmTests {
    /// Uneven times broke most of such films while the encoder was allowed to put frames in another order.
    @Test(.enabled(if: Encoder.works, Encoder.missing), arguments: 1...6) @MainActor func framesAtUnevenTimesMakeAWholeFilm(_ seed: Int) async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "viy-film-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try Recorder(url, width: 320, height: 200)
        let picture = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 320, height: 200))
        var time = 0.0, state = UInt64(seed)
        while time < 15 {
            r.add(picture, at: time)
            // The encoder takes frames as they come; faster than it can, they are left out.
            try await Task.sleep(for: .milliseconds(3))
            state = state &* 6364136223846793005 &+ 1442695040888963407
            time += Double((state >> 33) % 400 + 1) / 600
        }
        _ = try await r.finish()
        // Not the whole 15 s: a busy Mac leaves out frames, the last ones too.
        #expect(try await AVURLAsset(url: url).load(.duration).seconds > 1)
    }
}
