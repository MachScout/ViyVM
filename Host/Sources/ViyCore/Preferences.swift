import Foundation

/// What ViyVM remembers for later runs, in `settings.json` in Application Support.
public struct Preferences: Codable, Equatable, Sendable {
    /// The folder with images and VMs.
    public var home: String?
    public var language: Speech.Choice?
    public var newVM: NewVM?
    /// More folders with VMs, besides the one in `home`.
    public var folders: [String]?
    /// Other Macs whose VMs are used from here.
    public var macs: [Mac]?

    static func file(_ support: URL) -> URL { support.appending(path: "settings.json") }

    /// A field that can't be read counts as not set, and does not take the others along.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        home = try? c.decodeIfPresent(String.self, forKey: .home)
        language = try? c.decodeIfPresent(Speech.Choice.self, forKey: .language)
        newVM = try? c.decodeIfPresent(NewVM.self, forKey: .newVM)
        folders = try? c.decodeIfPresent([String].self, forKey: .folders)
        macs = try? c.decodeIfPresent([Mac].self, forKey: .macs)
    }
    init() {}

    public static func read(support: URL = Home.defaultURL) -> Preferences {
        (try? JSONDecoder().decode(Preferences.self, from: Data(contentsOf: file(support)))) ?? Preferences()
    }

    /// Fields that this version does not know stay in the file.
    public static func update(support: URL = Home.defaultURL, _ change: (inout Preferences) -> Void) throws {
        func fields(_ d: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] }
        let url = file(support)
        var all = (try? Data(contentsOf: url)).flatMap(fields) ?? [:]
        var s = read(support: support)
        let before = fields(try JSONEncoder().encode(s)) ?? [:]
        change(&s)
        let after = fields(try JSONEncoder().encode(s)) ?? [:]
        for k in before.keys where after[k] == nil { all[k] = nil }
        all.merge(after) { $1 }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: url, options: .atomic)
    }
}
