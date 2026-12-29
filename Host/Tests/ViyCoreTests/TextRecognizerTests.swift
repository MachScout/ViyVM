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
}
