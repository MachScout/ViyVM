import AppKit
import ViyCore
import ViyProtocol

/// The events of the VM as they come, with a search field.
@MainActor final class EventsWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow, text: NSTextView, name: String
    private(set) var shown = false
    private var reading: Task<Void, Never>?
    private var cursor: String?
    var onClose: () -> Void = {}

    init(name: String) {
        self.name = name
        let scroll = NSTextView.scrollableTextView()
        text = scroll.documentView as! NSTextView
        text.isEditable = false; text.usesFindBar = true; text.isIncrementalSearchingEnabled = true
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular); text.textContainerInset = NSSize(width: 6, height: 6)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 420), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init()
        relabel(); window.isReleasedWhenClosed = false; window.contentView = scroll; window.delegate = self
    }

    func relabel() { window.title = tr("Event Log — %1", name) }

    func show(_ log: EventLog) {
        if !shown {
            shown = true; window.center()
            reading = Task { [weak self] in
                while !Task.isCancelled, let self {
                    read(log)
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        window.makeKeyAndOrderFront(nil); NSApp.activate()
    }

    private func read(_ log: EventLog) {
        guard let page = try? log.page(.init(since: cursor, limit: 1000)) else { return }
        cursor = page.cursor
        guard !page.events.isEmpty, let store = text.textStorage else { return }
        // Follows new lines unless the person has scrolled up to read.
        let atEnd = text.visibleRect.maxY >= text.bounds.maxY - 20
        store.append(NSAttributedString(string: page.events.map { $0.line + "\n" }.joined(), attributes: [.font: text.font!, .foregroundColor: NSColor.labelColor]))
        if store.length > 2_000_000 { store.deleteCharacters(in: NSRange(location: 0, length: 500_000)) }
        if atEnd { text.scrollToEndOfDocument(nil) }
    }

    func windowWillClose(_ notification: Notification) { shown = false; reading?.cancel(); onClose() }
}
