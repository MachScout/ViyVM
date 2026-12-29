import AppKit
import SwiftUI
import Testing
import ViyCore
import ViyProtocol
@testable import ViyVMApp

/// The real table in a window off the screen.
@Suite(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "windows can only be drawn in the session of a user who is logged in")) @MainActor struct NetworkListTests {
    private let runner = FakeRunner(), w: NetworkWatch, window: NSWindow, table: NSTableView, scroll: NSScrollView

    init() async throws {
        w = NetworkWatch("test-a", ask: { [runner] in try await runner.answer($0, $1) }, standing: { nil })
        window = NSWindow(contentRect: NSRect(x: -5000, y: 0, width: 950, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = NSHostingView(rootView: NetworkList(watch: w)); window.orderBack(nil)
        let view = window.contentView!
        try await Self.until("there is a table") { LiveTests.find(NSTableView.self, in: view) != nil }
        table = LiveTests.find(NSTableView.self, in: view)!; scroll = table.enclosingScrollView!
    }

    private static func until(_ what: Comment, _ check: () -> Bool) async throws { for _ in 0..<3000 { if check() { return }; try await Task.sleep(for: .milliseconds(1)) }; Issue.record(what) }
    private func shown() async throws { try await Self.until("the table has the lines") { table.numberOfRows == w.shown.count } }
    /// So many new lines, each tenth of another host.
    private func come(_ n: Int) async throws {
        let last = w.lines.all.last?.id ?? 0, since = w.lines.cursor
        let page = NetworkLogPage(connections: [], lookups: (last + 1...last + n).map { NetworkLookup(id: $0, name: $0 % 10 == 0 ? "rare.example.com" : "a\($0).example.com", type: "A", began: Date(timeIntervalSince1970: 1_798_000_000 + Double($0)), result: "not_found") }, cursor: "r-\(last + n)", remaining: 0)
        await runner.set { $0.pages = [since: page] }
        await w.look(); try await shown()
    }
    private var isAtEnd: Bool { scroll.documentVisibleRect.maxY >= table.frame.height - 1 }
    private var top: Int { table.rows(in: table.visibleRect).location }

    @Test func theNewestLineIsInSightUnlessOneReadsFurtherUp() async throws {
        defer { window.close() }
        for n in [3, 100, 40] { try await come(n); try await Self.until("the end is in sight") { isAtEnd } }
        table.scrollRowToVisible(20); #expect(!isAtEnd && w.isReading)
        let place = top; try await come(40); try await Task.sleep(for: .milliseconds(50)); #expect(top == place && w.isReading)
        table.scrollRowToVisible(table.numberOfRows - 1); #expect(isAtEnd && !w.isReading)
        try await come(40); try await Self.until("it follows again") { isAtEnd }
        // What a filter leaves ends with the newest too, and so does the whole list after it.
        table.scrollRowToVisible(20); w.text = "rare"; try await shown(); try await Self.until("the end of what is left") { isAtEnd && !w.isReading }
        w.text = ""; try await shown(); try await Self.until("the end of all") { isAtEnd }
        w.clear(); try await shown(); try await come(100); try await Self.until("the end after clearing") { isAtEnd }
    }

    @Test func nothingChangesUnderAMovingFinger() async throws {
        defer { window.close() }
        try await come(100)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll); try await come(5); #expect(table.numberOfRows == 100)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll); await w.look(); try await Self.until("what waited is there") { table.numberOfRows == 105 }
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll); window.contentView = nil; #expect(!w.isScrolling, "a list that is gone holds nothing up")
    }
}

/// A real field in a window off the screen.
@Suite(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "windows can only be drawn in the session of a user who is logged in")) @MainActor struct NumberRowTests {
    private final class Sent { var all: [Double] = [] }

    @Test func numberIsSentWhenItsFieldIsLeft() async throws {
        let sent = Sent(), window = NSWindow(contentRect: NSRect(x: -5000, y: 0, width: 300, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        window.contentView = NSHostingView(rootView: NumberRow(title: "Delay", unit: "ms", value: 0) { sent.all.append($0); return true }); window.orderBack(nil)
        func until(_ what: Comment, _ check: () -> Bool) async throws { for _ in 0..<3000 { if check() { return }; try await Task.sleep(for: .milliseconds(1)) }; Issue.record(what) }
        try await until("there is a field") { LiveTests.find(NSTextField.self, in: window.contentView!) { $0.isEditable } != nil }
        let field = LiveTests.find(NSTextField.self, in: window.contentView!) { $0.isEditable }!
        func type(_ s: String) throws { #expect(window.makeFirstResponder(field)); let e = try #require(field.currentEditor() as? NSTextView); e.selectAll(nil); e.insertText(s, replacementRange: e.selectedRange()) }
        try type("25"); try await Task.sleep(for: .milliseconds(700)); #expect(sent.all.isEmpty, "it may be half typed")
        try type("250"); try await Task.sleep(for: .milliseconds(50)); window.makeFirstResponder(nil)
        try await until("it is sent") { sent.all == [250] }
        // On a busy Mac SwiftUI hears of all this at once, and then the field was never typed in for it.
        try type("300"); window.makeFirstResponder(nil)
        try await until("it is sent too") { sent.all == [250, 300] }
    }
}
