import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ViyProtocol

/// Text found on a picture, with its frame in pixels from the top left.
public struct RecognizedText: Codable, Sendable, Equatable {
    public var text: String
    public var frame: Rect
    public var center: (x: Double, y: Double) { (frame.x + frame.width / 2, frame.y + frame.height / 2) }
    public init(text: String, frame: Rect) { self.text = text; self.frame = frame }
}

/// Asks the `viy-ocr` program, which stays running between pictures. Requests go one after another.
public final class TextRecognizer: @unchecked Sendable {
    public static let shared = TextRecognizer(program: Programs.text)

    private let program: URL
    private let queue = DispatchQueue(label: "com.machscout.viyvm.ocr")
    // Used on the queue only.
    private var process: Process?
    private var input = FileHandle.nullDevice, output = FileHandle.nullDevice

    public init(program: URL) { self.program = program }

    private final class Box: @unchecked Sendable { var result: Result<[RecognizedText], any Error>? }

    /// Top to bottom. Small lone characters may be missed.
    /// The first use on a Mac takes about a minute while the system prepares the model. A request that
    /// ran out of time still finishes, so a later one is quick.
    public func read(_ image: CGImage, timeout: Double = 20) throws -> [RecognizedText] {
        let png = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { throw failed("can't encode the picture") }
        CGImageDestinationAddImage(d, image, nil)
        guard CGImageDestinationFinalize(d) else { throw failed("can't encode the picture") }
        let file = png as Data, box = Box(), done = DispatchSemaphore(value: 0)
        queue.async {
            // A program whose model did not load answers every later request with an error too, so a new one gets the second try.
            box.result = Result { do { return try self.ask(file) } catch { self.restart(); return try self.ask(file) } }
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success, let result = box.result else {
            throw ViyError(.timeout, "Text recognition gave no answer in \(Int(timeout)) seconds.",
                           hint: "Its first use on a Mac takes about a minute. Try again.")
        }
        return try result.get()
    }

    /// Prepares the model in the background.
    public func warmUp() {
        let c = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        guard let image = c?.makeImage() else { return }
        DispatchQueue.global(qos: .utility).async { _ = try? self.read(image, timeout: 0) }
    }

    private struct Answer: Decodable {
        struct Item: Decodable { var text: String; var x, y, width, height: Double }
        var texts: [Item]?
        var error: String?
    }

    private func ask(_ file: Data) throws -> [RecognizedText] {
        do {
            try startIfNeeded()
            try input.write(contentsOf: withUnsafeBytes(of: UInt32(file.count).bigEndian) { Data($0) } + file)
            let length = try take(4).reduce(0) { $0 << 8 | Int($1) }
            let answer = try JSONDecoder().decode(Answer.self, from: take(length))
            guard let texts = answer.texts else { throw failed(answer.error ?? "no answer") }
            return texts.map { RecognizedText(text: $0.text, frame: Rect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)) }
                .sorted { ($0.frame.y, $0.frame.x) < ($1.frame.y, $1.frame.x) }
        } catch let e as ViyError { throw e } catch {
            restart()
            throw failed(error.localizedDescription)
        }
    }

    private func restart() { process?.terminate(); process = nil }

    private func startIfNeeded() throws {
        if let process, process.isRunning { return }
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = program; p.standardInput = i; p.standardOutput = o
        try p.run()
        (process, input, output) = (p, i.fileHandleForWriting, o.fileHandleForReading)
    }

    private func take(_ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let part = try output.read(upToCount: count - data.count), !part.isEmpty else { throw CocoaError(.fileReadUnknown) }
            data += part
        }
        return data
    }

    private func failed(_ why: String) -> ViyError { ViyError(.internalError, "Text recognition failed: \(why).") }
}
