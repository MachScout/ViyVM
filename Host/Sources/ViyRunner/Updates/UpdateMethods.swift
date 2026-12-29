import Foundation
import ViyCore
import ViyProtocol

/// Updates of macOS, also to a beta, without an Apple Account.
enum UpdateMethods: MethodFile {
    static let acts = ["vm.update_status": false, "vm.update_progress": false, "vm.update_channel": true, "vm.update_install": true]

    /// The installation that goes on, or the last one. A process runs one VM.
    @MainActor private static var job: UpdateJob?
    /// Set while it is found out what to install.
    @MainActor private static var begins = false
    @MainActor static var running: UpdateProgress? { job.map(\.state).flatMap { $0.phase.ended ? nil : $0 } }

    @MainActor static func refuse(_ r: Request) throws { try refuse(r, running) }
    /// What would lead System Settings elsewhere, and what would switch the VM off while its system is being changed.
    @MainActor static func refuse(_ r: Request, _ running: UpdateProgress?) throws {
        guard let running else { return }
        let stops = r.method == "vm.stop" && r.params["force"]?.bool != true && running.phase.isDelicate
        guard stops || PermissionMethods.disturbing.contains(r.method) && r.method != "vm.update_install" || r.method == "vm.update_channel" else { return }
        throw ViyError(.updateRunning, "macOS in this VM is being updated now: \(running.line). Nothing was done.",
                       hint: "Wait for its end: viy update wait <vm>, or vm_update with action wait." + (stops ? " Switching the VM off by force now can break macOS in it." : " Looking at the screen is possible meanwhile."))
    }

    @MainActor static func answer(_ request: Request, _ host: VMHost, _ client: String) async throws -> Reply {
        let desk = HostDesk(host: host), updates = MacUpdates(desk: desk)
        switch request.method {
        case "vm.update_status":
            // In the middle of an update macOS has other things to do, and for a while nobody is there to ask.
            if let p = running { return Reply(try JSONValue(encoding: UpdateStatus(now: p.from, channel: (try? await updates.channel()) ?? UpdateChannel(kind: .own), unknown: "an update goes on", progress: p))) }
            var s = try await updates.status(ask: (request.params.decode() as UpdateStatusRequest).ask != false)
            s.progress = job?.state
            return Reply(try JSONValue(encoding: s))
        case "vm.update_channel": return Reply(try JSONValue(encoding: await updates.change(request.params.decode())))
        case "vm.update_install":
            let r: UpdateInstallRequest = try request.params.decode()
            if let p = running { return Reply(try JSONValue(encoding: p)) }
            guard !begins else { throw ViyError(.updateRunning, "Another client has just asked for an update of this VM.", hint: "Follow it: viy update wait <vm>") }
            begins = true
            defer { begins = false }
            guard host.bundle.meta.growth == nil else { throw ViyError(.badRequest, "macOS in the VM is still taking the new space on its disk.", hint: "Try again in a minute.") }
            let new = try await prepare(r, updates)
            new.onPhase = { [weak host] in host?.updateWent($0) }
            job = new; new.start()
            return Reply(try JSONValue(encoding: new.state))
        default:
            guard let job else { throw ViyError(.badRequest, "No update was begun since this VM was started.", hint: "See what is offered: viy update status <vm>") }
            return Reply(try JSONValue(encoding: await follow(job, request.params.decode())))
        }
    }

    /// Everything that can be known before the first click.
    @MainActor static func prepare(_ r: UpdateInstallRequest, _ updates: MacUpdates) async throws -> UpdateJob {
        let desk = updates.desk
        guard r.acceptLicense == true else {
            throw ViyError(.badRequest, "Installing macOS means agreeing to Apple's license for it. Nothing was done.", hint: "Read it at https://www.apple.com/legal/sla/ and add --accept-license (accept_license for vm_update).")
        }
        let now = try updates.now()
        guard let session = desk.sessionHello else { throw GuestConnection.gone }
        try GuestPart(session).needIdentifiers()
        guard await desk.source.status(brief: false).accessibility != false else { throw ViyError(.accessibilityNotGranted, "The guest tools have no Accessibility permission, and without it nobody can go through System Settings.", hint: "Update by hand in its window, or use an image that has the permission.") }
        // The permissions differ from version to version; of this part only the questions are used, which come in the way.
        guard let guide = SettingsGuide.all.first(where: { $0.version == now.major }) else { throw ViyError(.badRequest, "How to install updates in macOS \(now.version) is not known here. Nothing was done.", hint: "Update by hand in its window: viy show <vm>") }
        try await desk.checkPassword()
        let channel = try await updates.channel(), offer = try OfferList.choose(await updates.offers(), r.macos, now: now, channel: channel)
        func gb(_ n: Int64) -> String { String(format: "%.0f GB", Double(n) / 1e9) }
        if let free = try await updates.free(), free < offer.room {
            throw ViyError(.badRequest, "\(offer.title) needs about \(gb(offer.room)) free in the VM, and there are \(gb(free)). Nothing was installed.", hint: "Give it a larger disk: viy stop <vm>, then viy set <vm> --disk <GB>; or delete something there.")
        }
        // The disk image grows by what is written into it. Out of space on the Mac, the VM would break in the middle.
        if let free = desk.macSpace, free < offer.room { throw ViyError(.badRequest, "The VM's disk will grow by up to \(gb(offer.room)), and the Mac's disk has only \(gb(free)) free. Nothing was installed.") }
        return UpdateJob(desk, guide, from: now, offer, pace: updates.pace)
    }

    /// Answers when something has changed since `since`, at the end of the update, or when the time is out.
    @MainActor static func follow(_ job: UpdateJob, _ r: UpdateProgressRequest) async throws -> UpdateProgress {
        let end = ContinuousClock.now + .seconds(min(600, max(0, r.seconds ?? 0)))
        while let since = r.since, !job.progress.phase.ended, (r.phases == true ? job.phaseChange : job.progress.change) <= since, .now < end { try await Task.sleep(for: .milliseconds(300)) }
        return job.state
    }
}

extension VMHost {
    /// So that somebody who only looks at the events knows why the VM is silent.
    func updateWent(_ p: UpdateProgress) { events.append(GuestEvent(.macosUpdate, source: .host, details: p.line)); screenWindow.update() }
}
