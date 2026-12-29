import Foundation

/// The thread that crashed, from a report of macOS. The report comes from the VM, so nothing in it leads to a file outside of the build.
struct CrashStack: Equatable {
    struct Frame: Equatable { var image: String, path: String, uuid: String, offset: Int?, symbol: String? }
    var thread: String?
    var frames: [Frame]

    private struct Report: Decodable {
        struct Step: Decodable { var imageOffset, imageIndex, symbolLocation: Int?; var symbol: String? }
        struct Thread: Decodable { var triggered: Bool?; var name, queue: String?; var frames: [Step]? }
        struct Image: Decodable { var name, path, uuid: String? }
        var threads: [Thread]?, usedImages: [Image]?, lastExceptionBacktrace: [Step]?
    }

    /// Nil when it is not a report of a crash.
    init?(_ text: String) {
        guard let end = text.firstIndex(of: "\n"), let r = try? JSONDecoder().decode(Report.self, from: Data(text[end...].utf8)) else { return nil }
        let t = r.threads?.first { $0.triggered == true }, images = r.usedImages ?? []
        // An exception of Objective-C is thrown elsewhere than where the program is ended for it.
        guard let steps = r.lastExceptionBacktrace ?? t?.frames, !steps.isEmpty else { return nil }
        thread = t.flatMap { $0.queue ?? $0.name }
        frames = steps.map { s in
            let i = s.imageIndex.flatMap { images.indices.contains($0) ? images[$0] : nil }
            return Frame(image: i?.name ?? "?", path: i?.path ?? "", uuid: i?.uuid ?? "", offset: s.imageOffset.flatMap { $0 < 0 ? nil : $0 }, symbol: s.symbol.map { $0 + (s.symbolLocation.map { " + \($0)" } ?? "") })
        }
    }

    /// The file of the build that an image of the VM may be a copy of; its UUID tells whether it is. macOS leaves folders of the user out of
    /// the report (`/Users/USER/*/My.app/…`), so only the path from the product on counts.
    static func file(of path: String, copy: String, original: String) -> String? {
        let name = "/" + (copy as NSString).lastPathComponent
        guard let from = path.hasSuffix(name) ? path.endIndex : path.range(of: name + "/").map({ path.index(before: $0.upperBound) }) else { return nil }
        let rest = String(path[from...])
        return rest.utf8.split(separator: UInt8(ascii: "/")).contains { $0.elementsEqual("..".utf8) } ? nil : original + rest
    }

    /// `names`: what is known about places in one file of the build, given its UUID in the report; nil when the build is another one by now.
    func lines(copy: String, original: String, limit: Int = 20, names: (_ file: String, _ uuid: String, _ offsets: [Int]) -> [String]?) -> [String] {
        let shown = Array(frames.prefix(limit)), files = shown.map { Self.file(of: $0.path, copy: copy, original: original) }
        var told: [Int: String] = [:]
        for f in Set(files.compactMap { $0 }) {
            let these = shown.indices.filter { files[$0] == f && shown[$0].offset != nil }
            // All but the first are where a call comes back to, which may be the next line already.
            guard !these.isEmpty, let n = names(f, shown[these[0]].uuid, these.map { max(0, shown[$0].offset! - ($0 == 0 ? 0 : 1)) }), n.count == these.count else { continue }
            for (i, name) in zip(these, n) { told[i] = name }
        }
        return shown.indices.map { i in "\(i)  \(shown[i].image)  \(told[i] ?? shown[i].symbol ?? shown[i].offset.map { "+ \($0)" } ?? "?")" } + (frames.count > limit ? ["… \(frames.count - limit) more"] : [])
    }

    /// Asks Xcode. The debug information lies in the build folder, not in the product.
    static func names(_ file: String, _ uuid: String, _ offsets: [Int]) -> [String]? {
        guard let ids = try? MacReadings.output("/usr/bin/xcrun", ["dwarfdump", "--uuid", file], limit: 30), !uuid.isEmpty, ids.lowercased().contains("uuid: \(uuid.lowercased()) ") else { return nil }
        guard let out = try? MacReadings.output("/usr/bin/xcrun", ["atos", "-o", file, "-arch", "arm64", "-fullPath", "-offset"] + offsets.map { "0x" + String($0, radix: 16) }, limit: 120) else { return nil }
        return out.split(whereSeparator: \.isNewline).map { String($0).replacing(#/ \(in [^()]*\)/#, with: "") }
    }
}
