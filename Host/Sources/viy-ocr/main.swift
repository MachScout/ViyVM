// Reads text on pictures for viy. Kept apart and free of other code on purpose: the first recognition of a program
// the system has not seen makes it prepare the model for about a minute, and any change makes the program new.
//
// Input, repeated until end of file: 4 bytes of length (big-endian), an image file.
// Output for each: 4 bytes of length, JSON {"texts":[{"text","x","y","width","height"}]} or {"error":"…"}.
import CoreML
import Foundation
import ImageIO
import Vision

struct Item: Encodable { var text: String; var x, y, width, height: Double }
struct Answer: Encodable { var texts: [Item]?; var error: String? }

func read(_ count: Int) -> Data? {
    var data = Data()
    while data.count < count {
        guard let part = try? FileHandle.standardInput.read(upToCount: count - data.count), !part.isEmpty else { return nil }
        data += part
    }
    return data
}

/// All these programs share one cache of the prepared model, and when five prepared it at once on 2026-12-24, all failed.
/// So only one at a time goes until its first success. A stuck one holds the others up for two minutes at most.
func alone<T>(_ work: () -> T) -> T {
    let lock = open(NSTemporaryDirectory() + "com.machscout.viyvm.ocr.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard lock >= 0 else { return work() }
    defer { close(lock) }
    let end = Date().addingTimeInterval(120)
    while flock(lock, LOCK_EX | LOCK_NB) != 0, Date() < end { usleep(100_000) }
    return work()
}

func recognize(_ file: Data) -> Answer {
    guard let source = CGImageSourceCreateWithData(file as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        return Answer(error: "not a picture")
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.recognitionLanguages = ["en-US"]
    // On 2026-12-24 the system often failed to prepare the model for the Neural Engine and the GPU, with another error each time.
    // The CPU takes 0.15 s for a screen, but its model goes through the same compiler, which needs half a minute and may fail too.
    // After a failure `TextRecognizer` starts this program again.
    if #available(macOS 14, *) {
        for (stage, devices) in (try? request.supportedComputeStageDevices) ?? [:] {
            if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) { request.setComputeDevice(cpu, for: stage) }
        }
    }
    do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { return Answer(error: error.localizedDescription) }
    let w = Double(image.width), h = Double(image.height)
    return Answer(texts: (request.results ?? []).compactMap { r in
        guard let best = r.topCandidates(1).first else { return nil }
        let b = r.boundingBox
        return Item(text: best.string, x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h)
    })
}

var ready = false
while let head = read(4) {
    let length = head.reduce(0) { $0 << 8 | Int($1) }
    guard length <= 256 << 20, let file = read(length) else { exit(1) }
    let answer = autoreleasepool { ready ? recognize(file) : alone { recognize(file) } }
    if answer.error == nil { ready = true }
    let json = try JSONEncoder().encode(answer)
    let size = withUnsafeBytes(of: UInt32(json.count).bigEndian) { Data($0) }
    try FileHandle.standardOutput.write(contentsOf: size + json)
}
