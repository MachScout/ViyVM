import CoreGraphics
import Foundation
import ViyProtocol

/// Reads a large picture in parts, because the text recognition of macOS makes every picture small first and loses small words with that. No error tells it.
///
/// Measured on 2026-12-29 with the login window of 27.3.1 at 2560×1664, where "Enter Password" is 15 pixels high: never found in the whole picture, also
/// not in one twice as large. In a part of it, with the words in 25 different places: 15 times of 25 at 1280×832, 21 at 800×520, always up to 768×768.
enum TextParts {
    static let side = 720
    /// A line that is not longer than the first one is whole in at least one part.
    static let overlap = (x: 240, y: 100)

    struct Found { var text: RecognizedText; var part: Int; var cutLeft = false, cutRight = false }

    static func frames(_ width: Int, _ height: Int) -> [CGRect] {
        func cut(_ all: Int, _ lap: Int) -> [(at: Int, length: Int)] {
            guard all > side else { return [(0, all)] }
            let n = (all - lap + side - lap - 1) / (side - lap)
            return (0..<n).map { ($0 * (all - side) / (n - 1), side) }
        }
        let columns = cut(width, overlap.x)
        return cut(height, overlap.y).flatMap { y in columns.map { CGRect(x: $0.at, y: y.at, width: $0.length, height: y.length) } }
    }

    /// The texts of one part, in the place that they have in the whole picture.
    static func place(_ texts: [RecognizedText], _ part: Int, _ frame: CGRect, of size: (width: Int, height: Int)) -> [Found] {
        texts.compactMap { t in
            let edge = 4.0, f = t.frame
            // Cut through the middle of its letters: the part above or below has it whole.
            if f.y < edge && frame.minY > 0 || f.y + f.height > frame.height - edge && Int(frame.maxY) < size.height { return nil }
            var out = Found(text: t, part: part)
            out.cutLeft = f.x < edge && frame.minX > 0; out.cutRight = f.x + f.width > frame.width - edge && Int(frame.maxX) < size.width
            out.text.frame.x += frame.minX; out.text.frame.y += frame.minY
            return out
        }
    }

    /// Lines that a cut went through, whole again.
    static func joined(_ parts: [Found]) -> [RecognizedText] {
        var cut = parts.filter { $0.cutLeft || $0.cutRight }.sorted { $0.text.frame.x < $1.text.frame.x }, joined: [RecognizedText] = []
        while !cut.isEmpty {
            var line = cut.removeFirst()
            while line.cutRight, let i = cut.firstIndex(where: { $0.cutLeft && $0.part != line.part && sameRow($0.text.frame, line.text.frame) && join(line.text.text, $0.text.text) != nil }) {
                let next = cut.remove(at: i)
                line.text = RecognizedText(text: join(line.text.text, next.text.text)!, frame: union(line.text.frame, next.text.frame)); line.cutRight = next.cutRight; line.part = next.part
            }
            joined.append(line.text)
        }
        return joined
    }

    /// What was found in the whole picture and in its parts, each text once.
    static func together(_ whole: [RecognizedText], _ parts: [Found]) -> [RecognizedText] {
        var out: [RecognizedText] = []
        // The longest first, so that a piece of it is seen to be one.
        let all = (whole + parts.filter { !$0.cutLeft && !$0.cutRight }.map(\.text) + joined(parts)).enumerated().sorted { ($1.element.text.count, $0.offset) < ($0.element.text.count, $1.offset) }
        for (_, t) in all where !out.contains(where: { covers($0.frame, t.frame) && $0.text.contains(t.text) }) { out.append(t) }
        return out.sorted { ($0.frame.y, $0.frame.x) < ($1.frame.y, $1.frame.x) }
    }

    /// Two pieces of a line that have some letters in common. The last letter at a cut is often read as another one.
    static func join(_ left: String, _ right: String) -> String? {
        for (a, b) in [(0, 0), (1, 0), (0, 1), (1, 1), (2, 0), (0, 2), (2, 1), (1, 2), (2, 2)] {
            let l = left.dropLast(a), r = right.dropFirst(b)
            for n in stride(from: min(l.count, r.count), through: 4, by: -1) where l.suffix(n) == r.prefix(n) { return String(l + r.dropFirst(n)) }
        }
        return nil
    }

    private static func sameRow(_ a: Rect, _ b: Rect) -> Bool {
        abs(a.y + a.height / 2 - b.y - b.height / 2) < min(a.height, b.height) / 2 && b.x + b.width > a.x
    }
    private static func union(_ a: Rect, _ b: Rect) -> Rect {
        let x = min(a.x, b.x), y = min(a.y, b.y)
        return Rect(x: x, y: y, width: max(a.x + a.width, b.x + b.width) - x, height: max(a.y + a.height, b.y + b.height) - y)
    }
    /// Most of the second lies in the first.
    private static func covers(_ a: Rect, _ b: Rect) -> Bool {
        let w = min(a.x + a.width, b.x + b.width) - max(a.x, b.x), h = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
        return w > 0 && h > 0 && w * h > 0.5 * b.width * b.height
    }
}

extension TextRecognizer {
    /// Also the small texts of a large picture: first all of it, then its parts, 0.05 to 0.1 s for each. Ends as soon as what was found is `enough`.
    public func readClosely(_ image: CGImage, timeout: Double = 30, enough: ([RecognizedText]) -> Bool = { _ in false }) throws -> [RecognizedText] {
        let end = ContinuousClock.now + .seconds(timeout), whole = try read(image, timeout: min(20, timeout))
        let frames = TextParts.frames(image.width, image.height)
        guard frames.count > 1, !enough(whole) else { return whole }
        var parts: [TextParts.Found] = []
        for (i, f) in frames.enumerated() {
            let left = ContinuousClock.now.duration(to: end) / .seconds(1)
            guard left > 0, let part = image.cropping(to: f) else { throw ViyError(.timeout, "Not all of the screen was read in \(Int(timeout)) seconds.", hint: "This Mac may be busy. Try again.") }
            parts += TextParts.place(try read(part, timeout: min(20, left)), i, f, of: (image.width, image.height))
            // Texts that were found twice do no harm here. With many of them it takes long to leave these out, so that is done once.
            if enough(whole + parts.map(\.text) + TextParts.joined(parts)) { break }
        }
        return TextParts.together(whole, parts)
    }
}
