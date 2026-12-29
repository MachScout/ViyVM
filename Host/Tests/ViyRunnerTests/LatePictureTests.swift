import CoreImage
import Foundation
import Testing
import ViyProtocol
@testable import ViyRunner

/// A recording that is asked for before the VM draws anything.
@Suite @MainActor struct LatePictureTests {
    private func film(_ name: String) -> URL { FileManager.default.temporaryDirectory.appending(path: "viy-late-\(name)-\(UUID().uuidString).mov") }

    @Test func theFilmBeginsWithTheFirstPicture() async throws {
        let url = film("a"), r = try Recorder(url, width: 64, height: 64)
        defer { try? FileManager.default.removeItem(at: url) }
        var there = false, told = 0
        r.start({ there ? CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64)) : nil }, began: { told += 1 }, over: {})
        #expect(await !r.begun(within: 0.2))
        #expect(told == 0 && !r.hasBegun && r.info.frames == 0 && r.info.seconds == 0 && !r.failed)
        there = true
        #expect(await r.begun(within: 10))
        #expect(told == 1 && r.hasBegun)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await r.finish().frames > 0)
        #expect(told == 1)
    }

    @Test func whoeverStopsItIsToldThatNoPictureCame() async throws {
        let url = film("b"), r = try Recorder(url, width: 64, height: 64)
        var told = 0
        r.start({ nil }, began: { told += 1 }, over: { told += 10 })
        #expect(await !r.begun(within: 0.1))
        await #expect { try await r.finish() } throws: { ($0 as? ViyError)?.message.contains("no picture") == true && ($0 as? ViyError)?.code == .captureFailed }
        #expect(told == 0 && !FileManager.default.fileExists(atPath: url.path))
    }
}
