import AppKit
import Observation
import ViyCore
import ViyProtocol

/// The accounts, through `viy`: it is the only program that the Keychain lets read them. Values come here only after the person has confirmed, and leave soon.
@MainActor @Observable final class Accounts {
    typealias Runner = @Sendable (_ arguments: [String], _ input: Data?) async throws -> Data
    struct Problem: Identifiable { let id = UUID(); var title, text: String }

    private(set) var list: [CredentialSummary] = []
    private(set) var loaded = false
    /// Why the list can't be read.
    private(set) var unavailable: String?
    var problem: Problem?
    private(set) var busy = false

    /// Values of one account, for a minute.
    private(set) var shown: (account: String, values: ShownCredential, until: Date)?
    /// Fields of it that the person asked to see. Those only copied are not drawn.
    private(set) var open: Set<String> = []
    /// Seconds for which values stay here and in the clipboard.
    let patience: Double

    @ObservationIgnored private let run: Runner
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var clearing: Task<Void, Never>?
    @ObservationIgnored private var copied: Int?
    @ObservationIgnored private var quitting: (any NSObjectProtocol)?
    @ObservationIgnored private let board: NSPasteboard

    init(_ known: [CredentialSummary]? = nil, patience: Double = 60, board: NSPasteboard = .general, run: @escaping Runner = Accounts.viy) { list = known ?? []; loaded = known != nil; self.patience = patience; self.board = board; self.run = run }

    var machines: [CredentialSummary] { list.filter { Self.isMachine($0.account) } }
    var others: [CredentialSummary] { list.filter { !Self.isMachine($0.account) } }
    nonisolated static func isMachine(_ name: String) -> Bool { name == "macos" || name.hasPrefix("macos:") }

    func refresh() async {
        do {
            let now = try JSONDecoder().decode([CredentialSummary].self, from: await run(["credentials", "list", "--json"], nil))
            if now != list { list = now }
            unavailable = nil
        } catch { unavailable = Self.text(error) }
        loaded = true
    }

    // MARK: Looking

    /// Nil while the value is hidden. For one-time codes the one of the given moment.
    func value(_ field: String, of account: String, at time: Date = Date()) -> String? {
        guard open.contains(field) else { return nil }
        return held(field, of: account, at: time)
    }
    private func held(_ field: String, of account: String, at time: Date) -> String? {
        guard let shown, shown.account == account, time < shown.until else { return nil }
        return field == Credential.totp ? shown.values.codes.first { $0.until > time }?.code : shown.values.fields[field]
    }
    func codeEnds(_ time: Date) -> Date? { shown?.values.codes.first { $0.until > time }?.until }

    func show(_ field: String, of account: String) async { if await fetch(account) { open.insert(field) } }
    func hide(_ field: String) { open.remove(field) }

    /// Asks the person once for an account, then keeps its values for a minute.
    private func fetch(_ account: String) async -> Bool {
        if let shown, shown.account == account, Date() < shown.until { return true }
        guard !busy else { return false }
        forget(); busy = true; defer { busy = false }
        do {
            let d = JSONDecoder()
            let values = try d.decode(ShownCredential.self, from: await run(["credentials", "show", account, "--json"], nil))
            shown = (account, values, Date() + patience)
            hiding = Task { [weak self, patience] in try? await Task.sleep(for: .seconds(patience)); if !Task.isCancelled { self?.forget() } }
            return true
        } catch {
            // Saying no is not a problem to report.
            if (error as? ViyError)?.code != .userRefused { problem = Problem(title: tr("Couldn't show “%1”", account), text: Self.text(error)) }
            return false
        }
    }

    /// When the time is over, another account is chosen, or the window is no longer in front.
    func forget() { hiding?.cancel(); hiding = nil; if shown != nil { shown = nil }; if !open.isEmpty { open = [] } }

    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    func copy(_ field: String, of account: String) async {
        guard await fetch(account), let text = held(field, of: account, at: Date()) else { return }
        board.clearContents()
        board.setString(text, forType: .string); board.setString("", forType: Self.concealed)
        copied = board.changeCount
        if quitting == nil { quitting = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.clearBoard() } } }
        clearing?.cancel()
        clearing = Task { [weak self, patience] in try? await Task.sleep(for: .seconds(patience)); if !Task.isCancelled { self?.clearBoard() } }
    }
    /// Only while it still holds what was copied here.
    func clearBoard() { if let copied, board.changeCount == copied { board.clearContents() }; copied = nil }

    // MARK: Changing

    func save(_ account: String, _ edit: CredentialEdit) async -> CredentialSummary? {
        busy = true; defer { busy = false }
        do {
            let now = try JSONDecoder().decode(CredentialSummary.self, from: await run(["credentials", "edit", account, "--json"], try edit.json()))
            forget(); await refresh()
            return now
        } catch {
            if (error as? ViyError)?.code != .userRefused { problem = Problem(title: tr("Couldn't save “%1”", account), text: Self.text(error)) }
            return nil
        }
    }
    /// Forced only when the person has just read who uses it. Otherwise `viy` looks itself, and refuses when it can't tell.
    func remove(_ account: String) async {
        let known = list.first { $0.account == account }?.usedBy != nil
        do { _ = try await run(["credentials", "remove", account] + (known ? ["--force"] : []), nil); forget() } catch { problem = Problem(title: tr("Couldn't delete “%1”", account), text: Self.text(error)) }
        await refresh()
    }

    private static func text(_ error: any Error) -> String { let e = error as? ViyError; return [e?.message ?? error.localizedDescription, e?.hint].compactMap { $0 }.joined(separator: "\n") }

    /// Values go through pipes, which no other program can look into; arguments can be seen by all.
    nonisolated static func viy(_ arguments: [String], _ input: Data?) async throws -> Data {
        try await blocking {
            let p = Process(), out = Pipe(), err = Pipe(), feed = Pipe()
            p.executableURL = Programs.viy; p.arguments = arguments; p.standardOutput = out; p.standardError = err
            p.standardInput = input == nil ? FileHandle.nullDevice : feed
            try p.run()
            if let input { try? feed.fileHandleForWriting.write(contentsOf: input); try? feed.fileHandleForWriting.close() }
            let said = out.fileHandleForReading.readDataToEndOfFile(), complaint = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus != 0 else { return said }
            if let e = try? JSONDecoder().decode([String: ViyError].self, from: complaint)["error"] { throw e }
            throw ViyError(.internalError, String(decoding: complaint, as: UTF8.self).replacing("viy: ", with: ""))
        }
    }
}
