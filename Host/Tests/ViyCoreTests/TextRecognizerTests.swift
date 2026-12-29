import CoreGraphics
import Foundation
import Testing
import ViyProtocol
@testable import ViyCore

/// Talk to stand-in programs: the real one needs about a minute on its first run. `viy-e2e` covers it.
@Suite struct TextRecognizerTests {
    private func program(_ script: String) throws -> (TextRecognizer, URL) {
        let url = FileManager.default.temporaryDirectory.appending(path: "viy-ocr-\(UUID().uuidString)")
        try Data("#!/usr/bin/perl\n\(script)".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return (TextRecognizer(program: url), url)
    }
    private let image = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.makeImage()!
    private let serve = """
    $| = 1; binmode STDIN; binmode STDOUT; my $n = 0;
    while (read(STDIN, my $h, 4) == 4) { my $l = unpack("N", $h); read(STDIN, my $d, $l); $n++;
    """

    @Test func readsSortedTextFromOneProcess() throws {
        let (r, url) = try program(serve + #"my $j = qq({"texts":[{"text":"low$n","x":1,"y":9,"width":2,"height":2},{"text":"top","x":5,"y":1,"width":2,"height":4}]}); print pack("N", length $j) . $j; }"#)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try r.read(image).map(\.text) == ["top", "low1"])
        #expect(try r.read(image).last == RecognizedText(text: "low2", frame: Rect(x: 1, y: 9, width: 2, height: 2)))
    }

    @Test func reportsErrorsAndRestartsAfterACrash() throws {
        let (r, url) = try program(serve + #"exit 3 if -e "$0.crash"; my $j = '{"error":"bad"}'; print pack("N", length $j) . $j; }"#)
        let crash = url.path + ".crash"
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(atPath: crash) }
        #expect { try r.read(image) } throws: { ($0 as? ViyError)?.message.contains("bad") ?? false }
        FileManager.default.createFile(atPath: crash, contents: nil)
        #expect(code { _ = try r.read(image) } == .internalError)
        try FileManager.default.removeItem(atPath: crash)
        #expect { try r.read(image) } throws: { ($0 as? ViyError)?.message.contains("bad") ?? false }
    }

    @Test func slowAnswerDoesNotMixWithTheNext() throws {
        let (r, url) = try program(serve + #"select(undef, undef, undef, 0.4) if $n == 1; my $j = qq({"texts":[{"text":"n$n","x":1,"y":9,"width":2,"height":2}]}); print pack("N", length $j) . $j; }"#)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(code { _ = try r.read(image, timeout: 0.05) } == .timeout)
        #expect(try r.read(image).map(\.text) == ["n2"])
    }

    /// A program that failed to load its model never recovers; a new one does.
    @Test func startsAnotherProgramAfterAnError() throws {
        let (r, url) = try program(#"my $old = -e "$0.mark"; open(my $m, ">", "$0.mark"); close $m;"# + "\n" + serve
            + #"my $j = $old ? qq({"texts":[{"text":"n$n","x":1,"y":9,"width":2,"height":2}]}) : '{"error":"bad"}'; print pack("N", length $j) . $j; }"#)
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(atPath: url.path + ".mark") }
        #expect(try r.read(image).map(\.text) == ["n1"])
    }

    private func large(_ width: Int, _ height: Int) -> CGImage {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.makeImage()!
    }

    /// The stand-in finds a text only in its third picture, the second part of the screen.
    @Test func partsAreReadUntilItIsEnough() throws {
        let (r, url) = try program(serve + #"my $t = $n == 3 ? qq({"text":"found","x":100,"y":100,"width":50,"height":12}) : ""; my $j = qq({"texts":[$t]}); print pack("N", length $j) . $j; $n = 0 if $n == 13; }"#)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = large(2560, 1664), second = TextParts.frames(2560, 1664)[1]
        #expect(TextParts.frames(2560, 1664).count == 15 || TextParts.frames(2560, 1664).count == 12)
        let looks = Counter()
        let some = try r.readClosely(image) { looks.n += 1; return $0.contains { $0.text == "found" } }
        #expect(some == [RecognizedText(text: "found", frame: Rect(x: second.minX + 100, y: second.minY + 100, width: 50, height: 12))] && looks.n == 3)
        // A small picture is read once.
        #expect(TextParts.frames(640, 24).count == 1)
    }
    /// 40 different lines in each part. With a merge after each part this took many seconds more than reading.
    @Test func manyTextsAreMergedOnce() throws {
        let (r, url) = try program(serve + #"my $j = '{"texts":[' . join(",", map { my $y = 60 + $_ * 15; qq({"text":"a line of text $n $_","x":250,"y":$y,"width":200,"height":12}) } 0..39) . ']}'; print pack("N", length $j) . $j; }"#)
        defer { try? FileManager.default.removeItem(at: url) }
        let began = ContinuousClock.now, all = try r.readClosely(large(5120, 2880)) { _ in false }
        #expect(all.count > 1000 && began.duration(to: .now) < .seconds(8))
    }

    private final class Counter { var n = 0 }
}

@Suite struct TextPartsTests {
    @Test(arguments: [(1280, 800), (2560, 1664), (720, 720), (721, 100), (1920, 1080), (3840, 2160), (300, 5000)]) func everyPlaceIsWholeInOnePart(_ width: Int, _ height: Int) {
        let all = TextParts.frames(width, height), screen = CGRect(x: 0, y: 0, width: width, height: height)
        #expect(all.allSatisfy { screen.contains($0) && $0.width <= 720 && $0.height <= 720 })
        // A line as long and high as the overlap, wherever it is.
        let line = (width: min(width, 240), height: min(height, 100))
        for x in Set(stride(from: 0, through: width - line.width, by: 37)).union([width - line.width]) {
            for y in Set(stride(from: 0, through: height - line.height, by: 37)).union([height - line.height]) {
                let place = CGRect(x: x, y: y, width: line.width, height: line.height)
                #expect(all.contains { $0.contains(place) }, "\(place)")
            }
        }
    }

    private func t(_ s: String, _ x: Double, _ y: Double, _ width: Double) -> RecognizedText { RecognizedText(text: s, frame: Rect(x: x, y: y, width: width, height: 14)) }

    @Test func aLineThatWasCutIsWholeAgain() {
        let size = (width: 1200, height: 720), left = CGRect(x: 0, y: 0, width: 720, height: 720), right = CGRect(x: 480, y: 0, width: 720, height: 720)
        // The letter at the cut was read wrong.
        let parts = TextParts.place([t("The quick brown fox jumpz", 200, 50, 520), t("OK", 500, 90, 20)], 0, left, of: size)
            + TextParts.place([t("wn fox jumps over the dog", 0, 50, 500), t("OK", 20, 91, 20)], 1, right, of: size)
        #expect(TextParts.together([], parts).map(\.text) == ["The quick brown fox jumps over the dog", "OK"])
        #expect(TextParts.together([], parts)[0].frame == Rect(x: 200, y: 50, width: 780, height: 14))
    }

    @Test func eachTextIsToldOnce() {
        let part = CGRect(x: 0, y: 0, width: 720, height: 720), found = TextParts.place([t("Enter Password", 300, 500, 90), t("Save", 10, 10, 30)], 0, part, of: (1200, 720))
        #expect(TextParts.together([t("Save As…", 10, 10, 60)], found).map(\.text) == ["Save As…", "Enter Password"])
        // The same word in two places is two texts.
        #expect(TextParts.together([], TextParts.place([t("OK", 10, 10, 20), t("OK", 10, 60, 20)], 0, part, of: (1200, 720))).count == 2)
    }

    @Test func aLineCutThroughItsMiddleIsLeftToTheOtherPart() {
        #expect(TextParts.place([t("half", 100, 706, 40)], 0, CGRect(x: 0, y: 0, width: 720, height: 720), of: (720, 1200)).isEmpty)
        // At the edge of the screen there is no other part.
        #expect(TextParts.place([t("whole", 100, 706, 40)], 0, CGRect(x: 0, y: 0, width: 720, height: 720), of: (720, 720)).count == 1)
    }
}
