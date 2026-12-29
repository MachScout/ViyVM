import Foundation
import ViyCore
import ViyProtocol

/// Where macOS in a VM looks for updates, and what it finds. All of it goes through commands as root, so the guest tools need nothing new.
@MainActor struct MacUpdates {
    let desk: any UpdateDesk
    /// Shorter in tests.
    var pace = 1.0
    static let domain = "com.apple.MobileAsset", audience = "MobileAssetAssetAudience", catalog = "MobileAssetServerURL-com.apple.MobileAsset.SoftwareUpdate"

    /// Throws when the guest tools can't run anything as root.
    func now() throws -> MacBuild {
        _ = try CommandMethods.plan(ExecRequest(command: ["/usr/bin/true"], root: true), desk.rootHello)
        guard let h = desk.rootHello, let os = h.os else { throw ViyError(.updateFailed, "The guest tools did not say which macOS this is.") }
        return MacBuild(version: os, build: h.build)
    }

    func status(ask: Bool) async throws -> UpdateStatus {
        var s = try await UpdateStatus(now: now(), channel: channel(), free: free())
        guard ask else { s.unknown = "Apple was not asked"; return s }
        do { s.offers = try await offers() } catch let e as ViyError where e.code == .updateFailed || e.code == .timeout { s.unknown = e.message }
        return s
    }

    /// Of a user that has no such settings `defaults export` prints an empty list.
    func channel() async throws -> UpdateChannel {
        let r = try await desk.asRoot(["/usr/bin/defaults", "export", Self.domain, "-"], timeout: 20)
        guard r.status == 0, let all = try? PropertyListSerialization.propertyList(from: Data(r.output.utf8), format: nil) as? [String: Any] else {
            throw ViyError(.updateFailed, "The update channel could not be read: \(r.errors.prefix(200))")
        }
        return BetaChannel.channel(audience: all[Self.audience] as? String, catalog: all[Self.catalog] as? String)
    }

    func free() async throws -> Int64? {
        let r = try await desk.asRoot(["/bin/df", "-k", "/System/Volumes/Data"], timeout: 20)
        return Self.free(r.output)
    }
    /// The fourth column of the second line, in kilobytes.
    static func free(_ df: String) -> Int64? {
        let lines = df.split(whereSeparator: \.isNewline), parts = lines.last?.split(separator: " ") ?? []
        return lines.count == 2 && parts.count > 5 ? Int64(parts[3]).map { $0 * 1024 } : nil
    }

    /// Asks Apple; takes some seconds to some minutes.
    func offers() async throws -> [MacOffer] {
        let r = try await desk.asRoot(["/usr/sbin/softwareupdate", "--list"], timeout: 300)
        guard !r.timedOut else { throw ViyError(.timeout, "macOS asked Apple for 5 minutes and got no answer.") }
        // What it found goes to the one, what it says about it to the other.
        let now = try now(), found = try OfferList.read(r.output + "\n" + r.errors)
        return found.filter { $0.build == nil || $0.build != now.build }
    }

    /// Changes the channel and tells what is offered in it.
    func change(_ r: UpdateChannelRequest) async throws -> UpdateStatus {
        let now = try now()
        if r.channel == .release {
            guard r.macos == nil, r.audience == nil, r.catalog == nil else { throw ViyError(.badRequest, "The release channel has no macOS, audience or catalog.") }
            let old = try await channel()
            // Deleting what is not there is an error for `defaults`.
            if old.audience != nil { try await defaults("delete", Self.audience) }
            if old.catalog != nil { try await defaults("delete", Self.catalog) }
        } else {
            guard r.channel == .beta || r.audience != nil else { throw ViyError(.badRequest, "Values of your own are an audience and a catalog.") }
            let v = try BetaChannel.values(r, major: now.major)
            try await defaults("write", Self.audience, "-string", v.audience); try await defaults("write", Self.catalog, "-string", v.catalog)
        }
        let set = try await channel()
        guard r.channel == .release ? set.kind == .release : set.kind != .release else { throw ViyError(.updateFailed, "macOS did not keep the new channel: it is \(set.words).") }
        // They read the values when they start. One that does not run will read them then.
        for p in ["mobileassetd", "betaenrollmentd"] { _ = try await desk.asRoot(["/usr/bin/killall", "-HUP", p], timeout: 20) }
        var s = try await status(ask: true)
        // Right after the change macOS may still answer from the old channel, or not at all; nothing shows when it is ready.
        for _ in 0..<2 where s.offers.map({ $0.contains(where: \.beta) == (r.channel != .release) }) != true {
            try await Task.sleep(for: .seconds(5 * pace))
            s = try await status(ask: true)
        }
        return s
    }
    private func defaults(_ words: String...) async throws {
        let r = try await desk.asRoot(["/usr/bin/defaults", words[0], Self.domain] + words.dropFirst(), timeout: 20)
        guard r.status == 0 else { throw ViyError(.updateFailed, "The update channel was not changed: \((r.errors.isEmpty ? r.output : r.errors).prefix(200))") }
    }
}
