import AppKit
import SwiftUI
import ViyCore
import ViyProtocol

/// The network of one machine: what goes on there, and what is done to it. It stays open beside the screen of the machine.
struct NetworkWindow: View {
    var desk: Desk
    @State private var watch: NetworkWatch
    @Environment(\.openWindow) private var openWindow

    init(desk: Desk, watch: NetworkWatch) { self.desk = desk; _watch = State(initialValue: watch) }

    static let paneWidth = 330.0

    var body: some View {
        HStack(spacing: 0) {
            // What was seen stays for reading when the machine stops.
            if watch.phase == .on || !watch.lines.all.isEmpty {
                NetworkList(watch: watch)
                Divider()
                Group { if let s = watch.status { NetworkPane(watch: watch, status: s) } else { note } }.frame(width: Self.paneWidth)
            } else { note }
        }
        .frame(minWidth: 860, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        .navigationTitle(tr("Network of “%1”", watch.name))
        .task { await watch.run() }
        .sheet(item: $watch.editing) { NetworkRuleSheet(watch: watch, editing: $0) }
        .alert(watch.problem?.title ?? "", isPresented: Binding(get: { watch.problem != nil && watch.editing == nil }, set: { if !$0 { watch.problem = nil } }), presenting: watch.problem) { _ in Button(tr("OK")) {} } message: { Text($0.text) }
    }

    // MARK: Without a list

    private var note: some View {
        let seen = !watch.lines.all.isEmpty
        return VStack(spacing: 0) {
            if watch.phase == .loading {
                VStack(spacing: 12) { ProgressView(); if let t = watch.trouble { Text(t).foregroundStyle(.secondary).multilineTextAlignment(.center) } }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label(Self.title(watch.phase, watch.mode, watch.name, seen: seen), systemImage: watch.phase == .gone ? "questionmark.circle" : watch.phase == .off && (watch.mode == .control || seen) ? "power" : "network.slash")
                } description: { Text(Self.advice(watch.phase, watch.mode, canControl: Self.canControl, seen: seen)) } actions: {
                    if Self.canControl, watch.phase == .withoutControl || watch.phase == .off && watch.mode != .control { Button(tr("Settings…")) { openWindow(id: "machines"); desk.sheet = .configure(watch.name) } }
                }
            }
            if let c = watch.recorded { RecordedFile(capture: c).padding() }
        }
    }

    static var canControl: Bool { if #available(macOS 26, *) { true } else { false } }

    /// One that is usually without control may have run with it once, from the terminal or for an agent. Then its connections are there to be `seen`.
    static func title(_ p: NetworkWatch.Phase, _ mode: NetworkMode, _ name: String, seen: Bool = false) -> String {
        switch p {
        case .gone: tr("There is no machine “%1” here", name)
        case .off where mode == .control || seen: tr("The machine is off")
        default: tr("The network is not under control")
        }
    }
    static func advice(_ p: NetworkWatch.Phase, _ mode: NetworkMode, canControl: Bool, seen: Bool = false) -> String {
        switch p {
        case .loading, .on, .gone: return ""
        case .off where mode == .control: return tr("Its connections are shown while it runs. Rules hold until it is switched off; a machine with a saved state keeps them.")
        case .off, .withoutControl:
            let why = p == .off && seen ? "" : tr("The packets of this machine don't go through ViyVM, so they can be neither shown nor changed.") + "\n\n"
            guard canControl else { return why + tr("Network control needs macOS 26 or later on this Mac.") }
            return why + (p == .off ? tr("Choose the network mode “Under control” in its settings, then start it.")
                : tr("Control can't be switched on now: macOS in the machine would lose its network. Stop the machine, choose the network mode “Under control” in its settings, and start it again."))
        }
    }
}

/// Connections and questions to DNS as they come, the newest at the end.
struct NetworkList: View {
    @Bindable var watch: NetworkWatch
    @State private var selection: Int?

    var body: some View {
        let shown = watch.shown
        VStack(spacing: 0) {
            HStack {
                Picker(tr("Show"), selection: $watch.kind) {
                    Text(tr("All")).tag(NetworkLogRequest.Kind?.none)
                    Text(tr("Connections")).tag(NetworkLogRequest.Kind?.some(.connections))
                    Text(verbatim: "DNS").tag(NetworkLogRequest.Kind?.some(.lookups))
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField(tr("Filter"), text: $watch.text).textFieldStyle(.roundedBorder)
                    .overlay(alignment: .trailing) {
                        if !watch.text.isEmpty {
                            Button { watch.text = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.trailing, 5).help(tr("Show everything")).accessibilityLabel(tr("Show everything"))
                        }
                    }
                Button(tr("Clear")) { watch.clear() }.disabled(watch.lines.all.isEmpty).help(tr("Empty this list. The log itself stays, for agents and tests."))
            }.padding(8)
            Divider()
            table(shown)
            Divider()
            NetworkListBar(watch: watch, count: shown.count)
        }
    }

    private func table(_ shown: [NetworkLine]) -> some View {
        Table(shown, selection: $selection) {
            TableColumn(tr("Time")) { l in Text(l.began, format: Date.FormatStyle(locale: Speech.locale).hour().minute().second()).monospacedDigit().help(Speech.date(l.began)) }.width(min: 56, ideal: 58)
            TableColumn(tr("Type")) { l in Text(l.type) }.width(min: 45, ideal: 76)
            TableColumn(tr("Application")) { l in
                if !l.isLookup { Text(l.app ?? "—").foregroundStyle(l.app == nil ? .secondary : .primary).help(l.app ?? tr("The guest tools could not tell which application it was.")) }
            }.width(min: 60, ideal: 96)
            TableColumn(tr("Name")) { l in Text(l.host ?? "—").foregroundStyle(l.host == nil ? .secondary : .primary).truncationMode(.middle).help(l.host ?? tr("The name of the server is not known.")) }.width(min: 100, ideal: 173)
            TableColumn(tr("Address")) { l in Text(l.place).truncationMode(.middle).help(l.place) }.width(min: 90, ideal: 135)
            TableColumn(tr("Status")) { l in NetworkStateLabel(line: l) }.width(min: 90, ideal: 108)
            TableColumn(tr("Sent")) { l in size(l.sent) }.width(min: 50, ideal: 70).alignment(.trailing)
            TableColumn(tr("Received")) { l in size(l.received) }.width(min: 50, ideal: 70).alignment(.trailing)
        }
        .overlay { if shown.isEmpty { Text(watch.lines.all.isEmpty ? tr("Nothing yet") : tr("Nothing fits the filter")).foregroundStyle(.secondary).padding(8).background(.background, in: .capsule) } }
        .contextMenu(forSelectionType: Int.self) { ids in if let l = shown.first(where: { $0.id == ids.first }) { menu(l) } }
        .background { FollowsEnd(watch: watch) }
    }
    private func size(_ n: Int?) -> some View { Text(n.map { $0 == 0 ? "0" : Speech.size(Int64($0)) } ?? "").monospacedDigit().foregroundStyle(.secondary) }

    /// Lines move while the menu is open, so it names what it is about.
    @ViewBuilder private func menu(_ l: NetworkLine) -> some View {
        if let rules = watch.status?.rules, !l.target.isEmpty {
            Button(tr("Block “%1”…", l.target)) { watch.editing = rules.blocking(l.target) }
            if let h = l.host { Button(tr("Answer DNS for “%1”…", h)) { watch.editing = rules.answering(h) } }
            if let r = rules.block(for: l) { Button(tr("Unblock “%1”", r.words)) { watch.remove(r) } }
            if let r = rules.answer(for: l) { Button(tr("Take Back the DNS Answer for “%1”", r.name)) { watch.remove(r) } }
            Divider()
        }
        if let h = l.host { Button(tr("Copy the Name")) { copy(h) } }
        if !l.address.isEmpty { Button(tr("Copy the Address")) { copy(l.address) } }
    }
    private func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }
}

/// Apart from the list: the state changes more often than the lines, and the table is slow.
private struct NetworkListBar: View {
    var watch: NetworkWatch, count: Int

    var body: some View {
        HStack(spacing: 12) {
            if let s = watch.status { Text(tr("Open connections: %1", s.open)) }
            Text(tr("In the list: %1", count))
            Spacer()
            if watch.phase != .on { Text(tr("These lines are from an earlier run.")) } else if let t = watch.trouble { Text(t).foregroundStyle(.orange).lineLimit(1).help(t) } else if let s = watch.status {
                if s.oldTools == true { Text(tr("The guest tools are too old to name applications.")).foregroundStyle(.orange) }
                if s.overflow > 0 { Text(tr("Packets lost because this Mac was too slow: %1", s.overflow)).foregroundStyle(.orange) }
            }
        }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 6)
    }
}

/// All that a rule did has the same sign, whatever came of it.
struct NetworkStateLabel: View {
    var line: NetworkLine
    private var words: String { line.state.words + (line.byRule ? tr(", by a rule") : "") }

    var body: some View {
        Label { Text(line.state.words) } icon: { Image(systemName: icon).foregroundStyle(color).imageScale(.small) }
            .help([words, line.took.map { tr("Answered in %1 ms", Int($0.rounded())) }].compactMap { $0 }.joined(separator: "\n")).accessibilityLabel(words)
    }
    private var icon: String {
        if line.byRule { return "hand.raised.fill" }
        return switch line.state {
        case .open: "circle.fill"
        case .connecting, .waiting: "ellipsis"
        case .closed, .found: "checkmark"
        case .refused, .reset, .noAnswer, .notFound, .failed, .blocked: "exclamationmark.triangle"
        }
    }
    private var color: Color {
        if line.byRule { return .red }
        return switch line.state {
        case .open: .green
        case .connecting, .waiting, .closed, .found: .secondary
        case .refused, .reset, .noAnswer, .notFound, .failed, .blocked: .orange
        }
    }
}

/// Keeps the end of the table in sight as lines come, unless the person has scrolled up to read. `scrollTo` of SwiftUI would pull them back.
struct FollowsEnd: NSViewRepresentable {
    var watch: NetworkWatch

    func makeNSView(context: Context) -> Finder { Finder(watch) }
    func updateNSView(_ v: Finder, context: Context) {}

    final class Finder: NSView {
        private let watch: NetworkWatch
        private weak var scroll: NSScrollView?
        private var height: CGFloat = 0
        private var atEnd = true { didSet { watch.isReading = !atEnd } }

        init(_ watch: NetworkWatch) { self.watch = watch; super.init(frame: .zero) }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { watch.isReading = false; watch.isScrolling = false } else { DispatchQueue.main.async { [weak self] in self?.look() } }
        }

        private static func table(_ v: NSView) -> NSScrollView? { (v as? NSScrollView).flatMap { $0.documentView is NSTableView ? $0 : nil } ?? v.subviews.lazy.compactMap(table).first }
        /// The table is not in this view but beside it.
        private func look() {
            guard scroll == nil, window != nil, let s = sequence(first: self as NSView, next: \.superview).lazy.compactMap(Self.table).first, let d = s.documentView else { return }
            scroll = s; d.postsFrameChangedNotifications = true; s.contentView.postsBoundsChangedNotifications = true
            for (name, of, then) in [(NSView.frameDidChangeNotification, d, #selector(resized)), (NSView.boundsDidChangeNotification, s.contentView, #selector(moved)),
                                     (NSScrollView.willStartLiveScrollNotification, s, #selector(began)), (NSScrollView.didEndLiveScrollNotification, s, #selector(ended))] as [(Notification.Name, NSView, Selector)] {
                NotificationCenter.default.addObserver(self, selector: then, name: name, object: of)
            }
            toEnd()
        }
        @objc private func began() { watch.isScrolling = true }
        @objc private func ended() { watch.isScrolling = false }
        /// New lines move the content too, and that says nothing about the person.
        @objc private func moved() { if let s = scroll, let d = s.documentView, d.frame.height == height { atEnd = s.documentVisibleRect.maxY >= height - 20 } }
        @objc private func resized() {
            guard let new = scroll?.documentView?.frame.height else { return }
            let shorter = new < height
            height = new
            // A filter may leave so little that its end is in sight.
            if shorter { moved() }
            if atEnd { toEnd() }
        }
        private func toEnd() { guard let d = scroll?.documentView else { return }; height = d.frame.height; atEnd = true; d.scroll(NSPoint(x: 0, y: height)) }
    }
}
