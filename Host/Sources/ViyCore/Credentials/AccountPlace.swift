import Foundation
import ViyProtocol

/// Where an account would be typed: the application, and in a browser from where the page comes. The guest tools tell it.
public struct AccountPlace: Codable, Equatable, Sendable {
    public var app: AppInfo?
    /// As `WebOrigin` tells it. Empty when there is a page and nobody can tell from where it comes.
    public var page: String?
    /// What a person reads about the field. A page chooses its name itself.
    public var field: String?
    /// The focus of that moment, as in `FocusInfo`. It is nothing for a longer answer.
    public var token: String?
    public init(app: AppInfo? = nil, page: String? = nil, field: String? = nil) { self.app = app; self.page = page; self.field = field }
    public init(_ f: FocusInfo) {
        self.init(app: f.app, page: f.page, field: f.field.map { f in "the \(f.secure ? "password field" : f.editable ? "ordinary field" : f.role)" + (f.name.map { " \"\($0.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(80))\"" } ?? "") })
        token = f.token
    }

    /// Browsers whose tree of elements was seen to give the address of every page and frame. In no other one an account goes to a web site by its rule.
    static let tellTheirPage: Set<String> = ["com.apple.Safari"]
    private static let browsers = tellTheirPage.union(["com.apple.SafariTechnologyPreview", "com.google.Chrome", "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi",
                                                       "com.operasoftware.Opera", "company.thebrowser.Browser", "org.mozilla.firefox"])
    static func isBrowser(_ id: String) -> Bool { browsers.contains(id) || browsers.contains { id.hasPrefix($0 + ".") } }

    var isBrowser: Bool { app?.bundleID.map(Self.isBrowser) == true }
    /// Nil unless it is known well enough.
    var site: String? { app?.bundleID.map(Self.tellTheirPage.contains) == true && page != "" ? page : nil }

    /// What an answer for longer than once is about. Nil when that can't be told: then only this one time can be allowed.
    public var key: String? {
        guard let id = app?.bundleID, !id.isEmpty, page != "" else { return nil }
        guard isBrowser else { return page.map { "\(id) / \($0)" } ?? id }
        return site.map { "\(id) / \($0)" }
    }
    /// The focus has not moved since, and the page is the same. What nobody could tell is the same as nothing.
    public func isSame(_ other: AccountPlace) -> Bool { token != nil && token == other.token && app != nil && app?.pid == other.app?.pid && app?.bundleID == other.app?.bundleID && page == other.page }

    /// For the person who is asked, one thing in a line.
    public var lines: [String] {
        guard let app else { return ["into: ViyVM can't see which application and field this is"] }
        return [field.map { "into: \($0)" }, "application: \(app.name)" + (app.bundleID.map { " (\($0))" } ?? ""), page.map { "page from: \($0.isEmpty ? "unknown" : $0)" } ?? (isBrowser ? "page from: unknown" : nil)].compactMap { $0 }
    }
    /// For errors, after "The focus is in".
    public var words: String { (app?.name ?? "no application") + (page.flatMap { $0.isEmpty ? nil : " on a page from \($0)" } ?? (isBrowser || page == "" ? ", and the address of the page can't be read" : "")) }
}

/// Where an account may go. Both lists empty means everywhere.
public struct AccountBinding: Equatable, Sendable {
    /// Bundle identifiers.
    public private(set) var apps: [String] = []
    /// As `site` writes them.
    public private(set) var sites: [String] = []
    public init() {}
    public init(apps: [String], sites: [String]) throws { self.apps = try Self.sorted(apps, Self.app); self.sites = try Self.sorted(sites, Self.site) }
    private static func sorted(_ all: [String], _ check: (String) throws -> String) throws -> [String] { try Set(all.map(check)).sorted() }

    public var isEmpty: Bool { apps.isEmpty && sites.isEmpty }

    public static func app(_ text: String) throws -> String {
        guard text.wholeMatch(of: /[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+/) != nil, text.count <= 200 else {
            throw ViyError(.badRequest, "\"\(text.prefix(60))\" is not the bundle identifier of an application.", hint: "For example com.apple.Terminal. The one in front in a VM is in: viy state <vm> --json")
        }
        return text
    }

    /// `login.example.com` means `https://login.example.com`. `*.example.com` stands for all names under it. Only what is written with http goes without encryption.
    public static func site(_ text: String) throws -> String {
        let bad = ViyError(.badRequest, "\"\(text.prefix(60))\" is not a web site.", hint: "For example login.example.com, *.example.com or http://localhost:8080.")
        let whole = text.contains("://") ? text : "https://" + text, parts = whole.split(separator: "://", maxSplits: 1)
        guard parts.count == 2 else { throw bad }
        let star = parts[1].hasPrefix("*."), plain = star ? "\(parts[0])://\(parts[1].dropFirst(2))" : whole
        guard let origin = WebOrigin.of(plain), URLComponents(string: plain)?.user == nil else { throw bad }
        guard star else { return origin }
        // All of .com would be no rule.
        guard let host = URLComponents(string: origin)?.host, host.contains("."), host.contains(where: \.isLetter), !host.contains(":") else { throw bad }
        return origin.replacing("://", with: "://*.", maxReplacements: 1)
    }

    static func fits(_ site: String, _ page: String) -> Bool {
        guard let star = site.range(of: "://*.") else { return site == page }
        let scheme = site[..<star.lowerBound] + "://", rest = "." + site[star.upperBound...]
        return page.hasPrefix(scheme) && page.hasSuffix(rest) && page.count > scheme.count + rest.count
    }

    /// In a browser the site decides, and the browser too if one is named; everywhere else the application.
    func allows(_ p: AccountPlace) -> Bool {
        if isEmpty { return true }
        guard let id = p.app?.bundleID else { return false }
        guard p.isBrowser, !sites.isEmpty else { return apps.contains(id) }
        guard let page = p.site, sites.contains(where: { Self.fits($0, page) }) else { return false }
        return !apps.contains(where: AccountPlace.isBrowser) || apps.contains(id)
    }

    /// Throws when the account must not be typed there.
    public func check(_ p: AccountPlace, account: String) throws {
        guard !allows(p) else { return }
        let unread = p.isBrowser && !sites.isEmpty && p.site == nil
        throw ViyError(.wrongPlace, "The account \"\(account)\" is only for \((apps + sites).joined(separator: ", ")). The focus is in \(p.words). Nothing was typed.",
                       hint: unread ? "Sites are told apart only in Safari, with Accessibility and with guest tools as new as this viy." : "Go to the right place first. Only the user can change where an account may go.")
    }

    /// The pages of a browser that it opens; nil for all of them.
    private func pages(in browser: String) -> Set<String>? {
        if sites.isEmpty { return isEmpty || apps.contains(browser) ? nil : [] }
        return AccountPlace.tellTheirPage.contains(browser) && (!apps.contains(where: AccountPlace.isBrowser) || apps.contains(browser)) ? Set(sites) : []
    }

    /// Whether it lets the account go anywhere that the old one does not. A list that got shorter can do that too: without its only browser
    /// it opens Safari. So it compares what each browser may show, not the lists.
    func isLooser(than old: AccountBinding) -> Bool {
        if old.isEmpty { return false }
        if isEmpty || !Set(apps.filter { !AccountPlace.isBrowser($0) }).isSubset(of: old.apps) { return true }
        return AccountPlace.tellTheirPage.union((apps + old.apps).filter(AccountPlace.isBrowser)).contains { b in
            guard let before = old.pages(in: b) else { return false }
            guard let now = pages(in: b) else { return true }
            return !now.isSubset(of: before)
        }
    }
}
