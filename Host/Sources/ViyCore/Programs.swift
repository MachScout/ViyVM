import Foundation

/// Where the parts of ViyVM are: side by side in `build/`, or in `ViyVM.app`.
public enum Programs {
    public static var viy: URL { find("viy") }
    public static var text: URL { find("viy-ocr") }
    public static var guestTools: URL { find("guest-tools/ViyGuestTools.app") }
    public static var guestToolsDisk: URL { find("ViyGuestTools.img") }

    /// `viy` as a person would type its path: without the inner bundle.
    public static var command: URL { contents(here)?.appending(path: "Helpers/viy") ?? viy }

    /// Debug builds take the folder from VIY_PROGRAMS, for tests that run inside another program.
    static let here = folder ?? Bundle.main.executableURL!.resolvingSymlinksInPath().deletingLastPathComponent()

    private static var folder: URL? {
        #if DEBUG
        ProcessInfo.processInfo.environment["VIY_PROGRAMS"].map { URL(filePath: $0) }
        #else
        nil
        #endif
    }

    static func find(_ part: String, from here: URL = here) -> URL {
        let beside = here.appending(path: part)
        guard let app = contents(here) else { return beside }
        return switch part {
        case "viy": app.appending(path: "Helpers/ViyVM Runner.app/Contents/MacOS/viy")
        case "viy-ocr": app.appending(path: "Helpers/viy-ocr")
        default: app.appending(path: "Resources/\(part)")
        }
    }

    /// `ViyVM.app/Contents` for the application itself and for `viy` inside it.
    static func contents(_ here: URL) -> URL? {
        let p = here.standardizedFileURL.pathComponents
        guard p.suffix(2) == ["Contents", "MacOS"], p.count > 3 else { return nil }
        let own = here.deletingLastPathComponent()
        if p.suffix(4).first == "Helpers" { return own.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
        return own
    }
}
