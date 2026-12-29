import AppKit
import ViyProtocol

/// Text for Cmd+V, for what the keyboard can't type or types too slowly. The pasteboard is only lent: the text is a promise, so its
/// owner sees when it is read, and then puts back what was there.
@MainActor enum Pasteboard {
    private static var loan: Loan?
    /// An application may read more than once for one Cmd+V.
    private nonisolated static let afterwards = 0.5
    /// Nobody asked for it back: the runner is gone.
    private static let longest = 60.0

    nonisolated static func put(_ params: JSONValue) throws -> JSONValue {
        let r: PasteRequest = try params.decode()
        let new = DispatchQueue.main.sync { MainActor.assumeIsolated { begin(r.text) } }
        // Whoever watches the pasteboard reads it now, and then the application would not be noticed.
        new.watched = new.isRead(within: 0.1)
        return try JSONValue(encoding: PasteReady(watched: new.watched))
    }

    nonisolated static func restore(_ params: JSONValue) throws -> JSONValue {
        let r: PasteEnd = try params.decode()
        guard let l = DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { loan } }) else { throw ViyError(.badRequest, "Nothing was put on the pasteboard.") }
        var taken: Bool?
        if l.watched { Thread.sleep(forTimeInterval: min(1.5, r.within)) } else {
            taken = l.isRead(within: r.within)
            if taken == true { Thread.sleep(forTimeInterval: afterwards) }
        }
        let restored = DispatchQueue.main.sync { MainActor.assumeIsolated { end(l) } }
        return try JSONValue(encoding: PasteResult(taken: taken, restored: restored))
    }

    private static func begin(_ text: String) -> Loan {
        if let old = loan { _ = end(old) }
        let new = Loan(text)
        loan = new
        DispatchQueue.main.asyncAfter(deadline: .now() + longest) { if loan === new { _ = end(new) } }
        return new
    }
    private static func end(_ l: Loan) -> Bool {
        guard loan === l else { return false }
        loan = nil
        return l.giveBack()
    }

    private final class Loan: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
        private let text: String, before: [[(NSPasteboard.PasteboardType, Data)]]?, count: Int
        private let read = DispatchGroup()
        private let lock = NSLock()
        private var wasRead = false
        /// Read before any key was pressed. Set once, before the runner asks for the pasteboard back.
        var watched = false

        @MainActor init(_ text: String) {
            let board = NSPasteboard.general
            self.text = text; before = Self.contents(board)
            read.enter()
            // Not for the user's other devices.
            board.prepareForNewContents(with: .currentHostOnly)
            count = board.changeCount
            super.init()
            let item = NSPasteboardItem()
            item.setDataProvider(self, forTypes: [.string])
            // Programs that keep a history of the pasteboard leave out what has this mark.
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            board.writeObjects([item])
        }

        /// Nil when macOS would ask the person at the screen first; an empty list when there is nothing.
        @MainActor private static func contents(_ board: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]]? {
            guard board.types?.isEmpty == false else { return [] }
            if #available(macOS 15.4, *), board.accessBehavior != .alwaysAllow { return nil }
            return board.pasteboardItems?.map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
        }

        nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            item.setString(text, forType: type)
            lock.lock(); defer { lock.unlock() }
            if !wasRead { wasRead = true; read.leave() }
        }

        func isRead(within seconds: Double) -> Bool { read.wait(timeout: .now() + seconds) == .success }

        /// False when something else was put there meanwhile, or when what was there is not known.
        @MainActor func giveBack() -> Bool {
            let board = NSPasteboard.general
            guard board.changeCount == count else { return false }
            board.clearContents()
            guard let before else { return false }
            let items = before.map { parts in let item = NSPasteboardItem(); parts.forEach { item.setData($0.1, forType: $0.0) }; return item }
            return items.isEmpty || board.writeObjects(items)
        }
    }
}
