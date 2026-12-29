import AppKit
import ViyProtocol

/// Asks the person: a small window above all others, which takes neither the focus nor any key. So what is being typed elsewhere can't
/// answer it, and there is no button for Return. It shows one question at a time, the oldest first.
@MainActor public final class QuestionPanel {
    private let panel: NSPanel
    private let icon = NSImageView(), title = NSTextField(wrappingLabelWithString: ""), scope = NSTextField(wrappingLabelWithString: ""), rest = NSTextField(wrappingLabelWithString: ""), more = NSTextField(wrappingLabelWithString: "")
    private let details = NSTextView.scrollableTextView(), buttons = NSStackView()
    private var height: NSLayoutConstraint!
    private var clock: Task<Void, Never>?
    private var others = 0
    /// The person has seen the end of the text. Before that nothing can be allowed: what matters may stand below.
    private var wasRead = true, listens = false
    private var scrolled: (any NSObjectProtocol)?
    public private(set) var question: Question?
    public var onAnswer: (UUID, Question.Answer) -> Void = { _, _ in }
    /// The window that the question belongs to; it is shown on top of it. Nil when that one is hidden.
    public var over: () -> NSWindow? = { nil }

    /// Where a button comes up, the person may be about to click something else.
    static let deaf = Duration.milliseconds(800)
    private static let width: CGFloat = 600

    public init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false; panel.level = .floating; panel.hidesOnDeactivate = false; panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        icon.image = NSImage(systemSymbolName: "hand.raised.fill", accessibilityDescription: nil); icon.contentTintColor = .systemOrange
        icon.symbolConfiguration = .init(pointSize: 26, weight: .regular); icon.setContentHuggingPriority(.required, for: .horizontal)
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        for l in [scope, rest, more] { l.font = .systemFont(ofSize: NSFont.smallSystemFontSize); l.textColor = .secondaryLabelColor }
        let text = details.documentView as! NSTextView
        text.isEditable = false; text.isRichText = false; text.font = .monospacedSystemFont(ofSize: 11, weight: .regular); text.textContainerInset = NSSize(width: 4, height: 4)
        details.borderType = .bezelBorder
        buttons.spacing = 8
        let head = NSStackView(views: [icon, title]); head.alignment = .top; head.spacing = 10
        let all = NSStackView(views: [head, details, more, scope, rest, buttons])
        all.orientation = .vertical; all.alignment = .leading; all.spacing = 10; all.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        all.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(all); panel.contentView = content
        height = details.heightAnchor.constraint(equalToConstant: 60)
        NSLayoutConstraint.activate([
            all.topAnchor.constraint(equalTo: content.topAnchor), all.bottomAnchor.constraint(equalTo: content.bottomAnchor), all.leadingAnchor.constraint(equalTo: content.leadingAnchor), all.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            content.widthAnchor.constraint(equalToConstant: Self.width), height, details.widthAnchor.constraint(equalToConstant: Self.width - 32),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        ])
        more.textColor = .systemOrange
        let clip = details.contentView
        clip.postsBoundsChangedNotifications = true
        scrolled = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        for l in [title, scope, rest, more] { l.preferredMaxLayoutWidth = Self.width - (l === title ? 76 : 32) }
    }

    /// The questions that are open now.
    public func update(_ all: [Question]) {
        others = max(0, all.count - 1)
        guard let q = all.first else { clock?.cancel(); question = nil; panel.orderOut(nil); return }
        guard q.id != question?.id else { return tick() }
        question = q; listens = false
        fill(q)
        place()
        panel.orderFrontRegardless()
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [.announcement: q.title, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        clock?.cancel()
        clock = Task { [weak self] in
            try? await Task.sleep(for: Self.deaf)
            guard !Task.isCancelled else { return }
            self?.listens = true; self?.enable()
            while !Task.isCancelled, let self { tick(); try? await Task.sleep(for: .seconds(1)) }
        }
    }

    /// After the language was changed.
    public func relabel() { if let q = question { let read = wasRead; fill(q); wasRead = wasRead || read; more.isHidden = wasRead; enable() } }

    private func enable() { for case let b as AnswerButton in buttons.views { b.isEnabled = listens && (wasRead || b.answer == .no) } }

    private func look() {
        guard !wasRead, let text = details.documentView, details.contentView.bounds.maxY >= text.frame.maxY - 4 else { return }
        wasRead = true; more.isHidden = true; enable()
    }

    private func fill(_ q: Question) {
        panel.title = tr("ViyVM: a question")
        title.stringValue = q.title
        let text = details.documentView as! NSTextView
        text.string = q.details; text.scrollToBeginningOfDocument(nil)
        let box = (q.details as NSString).boundingRect(with: NSSize(width: Self.width - 64, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: text.font!])
        let whole = max(28, box.height.rounded(.up) + 14)
        height.constant = min(200, whole)
        wasRead = whole <= 200; more.isHidden = wasRead
        more.stringValue = tr("There is more text below. Scroll to its end before you allow this.")
        details.isHidden = q.details.isEmpty
        scope.stringValue = q.scope ?? ""; scope.isHidden = q.scope == nil
        buttons.setViews(q.choices.reversed().map { a in
            let b = AnswerButton(a) { [weak self] in self?.onAnswer(q.id, a) }
            b.title = q.button(a); b.isEnabled = false
            return b
        }, in: .trailing)
        tick()
        panel.layoutIfNeeded(); panel.setContentSize(panel.contentView!.fittingSize)
        // All of it at once: where the end is would otherwise be a guess, and `look` goes by it.
        if let l = text.textLayoutManager { l.ensureLayout(for: l.documentRange) }
        text.sizeToFit()
    }

    private func tick() {
        guard let q = question else { return }
        let left = max(0, Int((q.until - Date().timeIntervalSince1970).rounded(.up)))
        rest.stringValue = tr("Without an answer it is refused in %1 s.", left) + (others > 0 ? " " + tr("More questions are waiting: %1", others) : "")
    }

    private func place() {
        let size = panel.frame.size
        if let w = over(), w.isVisible, !w.isMiniaturized { return panel.setFrameTopLeftPoint(NSPoint(x: w.frame.midX - size.width / 2, y: w.frame.minY + w.contentLayoutRect.maxY - 40)) }
        guard let room = NSScreen.main?.visibleFrame else { return }
        panel.setFrameTopLeftPoint(NSPoint(x: room.maxX - size.width - 20, y: room.maxY - 20))
    }

    /// As with the mouse. False when there is no such button, or it does not listen yet.
    @discardableResult
    public func press(_ a: Question.Answer) -> Bool {
        guard let b = buttons.views.compactMap({ $0 as? AnswerButton }).first(where: { $0.answer == a }), b.isEnabled else { return false }
        // Not `performClick`: it runs a loop of events of its own, whose end may stop the main run loop. A program with an asynchronous `main`,
        // such as the tests, then ends at once with code 0.
        b.sendAction(b.action, to: b.target); return true
    }
    public var isShown: Bool { panel.isVisible }
    /// For looking at it in tests.
    public var view: NSView { panel.contentView! }
}

private final class AnswerButton: NSButton {
    let answer: Question.Answer
    private let run: () -> Void
    init(_ a: Question.Answer, _ run: @escaping () -> Void) {
        answer = a; self.run = run
        super.init(frame: .zero)
        bezelStyle = .rounded; controlSize = .small; font = .systemFont(ofSize: NSFont.smallSystemFontSize); refusesFirstResponder = true; target = self; action = #selector(pressed)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    /// The window is never active, and the first click has to count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func pressed() { run() }
}
