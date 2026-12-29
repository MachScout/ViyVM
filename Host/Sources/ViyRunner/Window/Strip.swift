import AppKit
import ViyCore

/// The line above the screen that always tells who controls the VM.
@MainActor final class Strip: NSView {
    static let height: CGFloat = 30
    struct Look: Equatable {
        var symbol: String, text: String, controlling: Bool
        var button: String?
    }

    /// What the strip says; `hint` is the short answer to a click while only watching.
    static func look(_ phase: Control.Phase, hint: Bool = false, shortcuts: Bool = false, paused: Bool = false) -> Look {
        if paused {
            // Control goes back also from a paused machine, and never without a warning.
            if case .returning(let s) = phase { return Look(symbol: "clock", text: tr("Paused · The agent is waiting · Control returns automatically in %1 s", s), controlling: true, button: tr("Keep Control")) }
            return Look(symbol: "pause.circle", text: phase == .waiting ? tr("Paused · The agent is waiting") : tr("Paused · The machine stands still"), controlling: false, button: tr("Continue"))
        }
        let out = shortcuts ? tr(" · ⌃⌥⎋ gives control back") : ""
        return switch phase {
        case .watching, .over:
            hint ? Look(symbol: "hand.raised", text: tr("Turn control on to interact with the machine"), controlling: false)
                 : Look(symbol: "eye", text: tr("Watching · Input from this Mac is off"), controlling: false)
        case .controlling: Look(symbol: "cursorarrow", text: tr("You are in control · The agent's input is paused") + out, controlling: true)
        case .waiting: Look(symbol: "clock", text: tr("You are in control · The agent is waiting") + out, controlling: true, button: tr("Give Control Back"))
        case .returning(let s): Look(symbol: "clock", text: tr("The agent is waiting · Control returns automatically in %1 s", s), controlling: true, button: tr("Continue"))
        }
    }

    private let icon = NSImageView(), label = NSTextField(labelWithString: ""), button = NSButton(title: "", target: nil, action: nil)
    private var now: Look?
    var onButton: () -> Void = {}

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        button.bezelStyle = .rounded; button.controlSize = .small; button.refusesFirstResponder = true
        button.target = self; button.action = #selector(pressed)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [icon, label, NSView(), button])
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
                                     row.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed() { onButton() }

    func show(_ look: Look) {
        guard look != now else { return }
        // A countdown would otherwise be read aloud every second.
        let spoken = now?.symbol != look.symbol || now?.button != look.button
        now = look
        icon.image = NSImage(systemSymbolName: look.symbol, accessibilityDescription: nil)
        icon.contentTintColor = look.controlling ? .black : .secondaryLabelColor
        label.stringValue = look.text
        label.textColor = look.controlling ? .black : .labelColor
        // Dark letters: white ones can't be read on orange.
        button.appearance = look.controlling ? NSAppearance(named: .aqua) : nil
        button.title = look.button ?? ""; button.isHidden = look.button == nil
        needsDisplay = true
        if spoken { NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: look.text, .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = (now?.controlling == true ? NSColor.systemOrange : .windowBackgroundColor).cgColor }
}
