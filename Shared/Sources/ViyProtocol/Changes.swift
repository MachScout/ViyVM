import Foundation

public struct ChangesRequest: Codable, Sendable {
    /// Whose last look to compare with; the client itself without it.
    public var observer: String?
    /// Seconds to wait for the first change; then a little longer until nothing moves.
    public var wait: Double?
    /// Only remember what is there now, unless there is something to compare with already.
    public var start: Bool?
    public init(observer: String? = nil, wait: Double? = nil, start: Bool? = nil) { self.observer = observer; self.wait = wait; self.start = start }
}

public struct WindowChange: Codable, Equatable, Sendable {
    /// `gone` is not on the screen any more: closed, hidden or minimized. The events tell which.
    public enum Kind: String, Codable, Sendable { case appeared, gone, moved, retitled, covered, uncovered }
    public var kind: Kind
    public var window: WindowInfo
    public var from: Rect?
    public var oldTitle: String?
    public init(_ kind: Kind, _ window: WindowInfo, from: Rect? = nil, oldTitle: String? = nil) { self.kind = kind; self.window = window; self.from = from; self.oldTitle = oldTitle }
}

/// What changed inside one window that is in front.
public struct ContentChange: Codable, Equatable, Sendable {
    public struct Pair: Codable, Equatable, Sendable {
        public var before, after: ElementInfo
        public init(before: ElementInfo, after: ElementInfo) { self.before = before; self.after = after }
    }
    public var window: WindowInfo?
    public var app: AppInfo?
    /// Seen for the first time: `added` is all of it.
    public var new: Bool
    public var added: [ElementInfo] = [], removed: [ElementInfo] = [], changed: [Pair] = []
    /// Elements that only have another place now.
    public var moved = 0
    /// Why a part of the window could not be compared.
    public var truncated: [String] = []
    public init(window: WindowInfo?, app: AppInfo?, new: Bool) { self.window = window; self.app = app; self.new = new }
    public var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty && moved == 0 }
}

/// What is different from the last look of the same observer.
public struct ScreenChanges: Codable, Equatable, Sendable {
    /// There was nothing to compare with: this is what is there now.
    public var first: Bool
    public var activeApp: AppInfo?
    public var previousApp: AppInfo?
    public var focused: WindowInfo?
    public var previousFocused: WindowInfo?
    public var windows: [WindowChange] = []
    public var contents: [ContentChange] = []
    /// False without Accessibility: then only windows and applications are compared.
    public var accessibility: Bool
    /// Seconds from the call to the first change.
    public var seconds: Double?
    public init(first: Bool, accessibility: Bool) { self.first = first; self.accessibility = accessibility }
    public var isEmpty: Bool { !first && previousApp == nil && previousFocused == nil && focused == nil && windows.isEmpty && contents.isEmpty }
}

public struct RecordingRequest: Codable, Sendable {
    /// Whole path on this Mac, ending in .mov or .mp4; the folder `recordings` of ViyVM without it.
    public var path: String?
    public var fps: Int?
    /// It stops by itself after this long.
    public var maxSeconds: Double?
    public init(path: String? = nil, fps: Int? = nil, maxSeconds: Double? = nil) { self.path = path; self.fps = fps; self.maxSeconds = maxSeconds }
}

public struct RecordingInfo: Codable, Equatable, Sendable {
    public var path: String
    public var seconds: Double
    public var frames: Int
    /// Size of the file; only when it is finished.
    public var bytes: Int?
    public init(path: String, seconds: Double, frames: Int, bytes: Int? = nil) { self.path = path; self.seconds = seconds; self.frames = frames; self.bytes = bytes }
}
