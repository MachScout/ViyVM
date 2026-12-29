import AppKit
import SwiftUI
import ViyCore
import ViyProtocol

/// What is done to the network of a machine, also by agents and in the terminal. Each change holds at once.
struct NetworkPane: View {
    var watch: NetworkWatch
    var status: NetworkStatus
    private var rules: NetworkRules { status.rules }

    var body: some View {
        Form {
            speed
            Section {
                ForEach(rules.block, id: \.words) { r in
                    row(r.words, r.how == .drop ? tr("no answer") : tr("refused"), edit: .block(r, isNew: false), remove: tr("Unblock “%1”", r.words)) { watch.remove(r) }
                }
                HStack { Spacer(); Button(tr("Block a Host…")) { watch.editing = .block(BlockRule(host: ""), isNew: true) } }
            } header: { Text(tr("Blocked Hosts")) }
            names
            recording
            Section { HStack { Spacer(); Button(tr("Reset All Rules")) { watch.set { $0.reset = true } }.disabled(rules.isEmpty) } } footer: {
                Text(tr("Rules hold until the machine is switched off. A saved machine keeps them.")).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .overlay(alignment: .topTrailing) { if watch.isChanging { ProgressView().controlSize(.small).padding(10) } }
    }

    // MARK: Sections

    private var speed: some View {
        Section {
            Toggle(tr("No network"), isOn: Binding(get: { rules.offline }, set: { on in watch.set { $0.offline = on } }))
            Group {
                Picker(tr("Network"), selection: Binding(get: { Speed(rules) }, set: { new in watch.set { new.apply(to: &$0) } })) {
                    Text(tr("Usual Speed")).tag(Speed.usual)
                    ForEach(NetworkPreset.allCases, id: \.self) { Text($0.words).tag(Speed.preset($0)) }
                    if Speed(rules) == .own { Divider(); Text(tr("Own numbers")).tag(Speed.own) }
                }
                number(tr("Delay each way"), tr("ms"), rules.delay) { $0.delay = $1 }
                number(tr("Loss each way"), "%", rules.loss) { $0.loss = $1 }
                number(tr("To the machine"), tr("kbit/s"), rules.down.map(Double.init), isWhole: true) { $0.down = Int($1) }
                number(tr("From the machine"), tr("kbit/s"), rules.up.map(Double.init), isWhole: true) { $0.up = Int($1) }
            }.disabled(rules.offline)
        } header: { Text(tr("Speed")) }
    }

    private var names: some View {
        Section {
            ForEach(rules.dns, id: \.name) { r in row(r.name, r.words, edit: .dns(r, isNew: false), remove: tr("Take Back the DNS Answer for “%1”", r.name)) { watch.remove(r) } }
            HStack { Spacer(); Button(tr("Add an Answer…")) { watch.editing = .dns(DNSRule(name: "", answer: .notFound), isNew: true) } }
            number(tr("Delay of answers"), tr("ms"), rules.dnsDelay) { $0.dnsDelay = $1 }
            number(tr("Lost questions"), "%", rules.dnsLoss) { $0.dnsLoss = $1 }
            Toggle(isOn: Binding(get: { rules.forcePlainDNS }, set: { on in watch.set { $0.forcePlainDNS = on } })) {
                Text(tr("Only plain DNS"))
                Text(tr("Closes the known ways to encrypted DNS and iCloud Private Relay: names asked for there are not seen here."))
            }
        } header: { Text(tr("DNS Answers")) }
    }

    private var recording: some View {
        Section {
            if let c = status.capture {
                LabeledContent { Button(tr("Stop")) { watch.stopRecording() }.disabled(watch.isChanging) } label: {
                    Text(tr("Recording…"))
                    Text(tr("Packets: %1 · %2", c.packets, Speech.size(Int64(c.bytes)))).monospacedDigit()
                    if c.full == true { Text(tr("The file has reached 1 GB and takes no more.")).foregroundStyle(.orange) }
                }
                RecordedFile(capture: c, isOver: false)
            } else {
                HStack { Spacer(); Button(tr("Record Packets")) { watch.record() }.disabled(watch.isChanging) }
                if let c = watch.recorded { RecordedFile(capture: c) }
            }
        } header: { Text(tr("Recording")) } footer: {
            Text(tr("Goes into a .pcap file, for example for Wireshark. It holds the contents of the packets: all that is sent and not encrypted.")).foregroundStyle(.secondary)
        }
    }

    // MARK: Rows

    private func row(_ title: String, _ what: String, edit: NetworkWatch.Editing, remove: String, _ f: @escaping () -> Void) -> some View {
        HStack {
            Button { watch.editing = edit } label: {
                VStack(alignment: .leading) { Text(title).lineLimit(1).truncationMode(.middle); Text(what).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle) }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).help(tr("Change the rule for “%1”", title))
            Button(action: f) { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help(remove).accessibilityLabel(remove)
        }
    }
    /// Without a value there is no limit, which a change says with 0.
    private func number(_ title: String, _ unit: String, _ value: Double?, isWhole: Bool = false, _ f: @escaping (inout NetworkChange, Double) -> Void) -> some View {
        NumberRow(title: title, unit: unit, value: value, isWhole: isWhole) { new in await watch.apply { f(&$0, new) } }
    }
}

/// How fast the network is: as usual, as one of the known ones, or by numbers of the person's own.
enum Speed: Hashable {
    case usual, preset(NetworkPreset), own

    init(_ r: NetworkRules) { self = r.hasUsualSpeed ? .usual : NetworkPreset.of(r).map(Speed.preset) ?? .own }

    func apply(to c: inout NetworkChange) {
        switch self {
        case .usual: c.delay = 0; c.loss = 0; c.down = 0; c.up = 0
        case .preset(let p): c.preset = p
        case .own: break
        }
    }
}

extension DNSRule {
    var words: String {
        switch answer {
        case .addresses: (addresses ?? []).joined(separator: ", ")
        case .notFound: tr("not found")
        case .refused: tr("refused")
        case .none: tr("no answer")
        }
    }
}

/// A number that is sent when it is finished, with Return or by leaving the field: a field with a format would send what is only half typed.
struct NumberRow: View {
    var title, unit: String
    var value: Double?
    var isWhole = false
    /// False when it was refused.
    var send: (Double) async -> Bool
    @State private var text = ""
    /// What the value looked like when it came last. A field that still says this was not touched by the person.
    @State private var given = ""
    @State private var sent: String?
    @FocusState private var isTyping: Bool

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, text: $text, prompt: value == nil ? Text(tr("no limit")) : nil).labelsHidden().multilineTextAlignment(.trailing).frame(width: 76).focused($isTyping).onSubmit(finish)
                Text(unit).foregroundStyle(.secondary).frame(width: 40, alignment: .leading).opacity(text.isEmpty && !isTyping ? 0 : 1)
            }
        }
        .onChange(of: value, initial: true) { let new = Self.words(value); if text == given { text = new }; given = new }
        .onChange(of: isTyping) { if !isTyping { finish() } }
        // On a busy Mac SwiftUI can hear of typing and leaving at once, and then nobody has typed for it. What stands in the field is sent
        // all the same, a moment later: a first letter can be here before the news that somebody types.
        .task(id: isTyping ? nil : text) { if (try? await Task.sleep(for: .milliseconds(500))) != nil, !isTyping { finish() } }
    }

    private func finish() {
        // Return sends it, and then the field is left.
        guard text != given, text != sent else { return }
        guard let new = Self.number(text, isWhole: isWhole) else { text = given; return }
        text = Self.words(value == nil && new == 0 ? nil : new); sent = text
        Task { if await !send(new) { text = given }; sent = nil }
    }

    static func words(_ v: Double?) -> String { v.map { $0.formatted(.number.grouping(.never).precision(.fractionLength(0...3)).locale(Speech.locale)) } ?? "" }
    /// Nothing means no limit, or no delay. What is too much or too little is left for the machine to refuse, with its reason.
    static func number(_ s: String, isWhole: Bool = false) -> Double? {
        let t = s.filter { !$0.isWhitespace }.replacing(",", with: ".")
        guard let n = t.isEmpty ? 0 : Double(t), !n.isNaN else { return nil }
        let near = min(max(n, -1), 1e12)
        return isWhole ? near.rounded() : near
    }
}

/// A file with packets, and the way to it.
struct RecordedFile: View {
    var capture: NetworkCapture
    var isOver = true
    private var url: URL { URL(filePath: capture.path) }

    var body: some View {
        LabeledContent {
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help(tr("Show in Finder")).accessibilityLabel(tr("Show in Finder"))
        } label: {
            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(capture.path)
            if isOver { Text(tr("Packets: %1 · %2", capture.packets, Speech.size(Int64(capture.bytes)))) }
        }
    }
}

/// One rule: whom to block, or what to answer. What the machine refuses is said here, and the sheet stays.
struct NetworkRuleSheet: View {
    var watch: NetworkWatch
    var editing: NetworkWatch.Editing
    @Environment(\.dismiss) private var dismiss
    @State private var host: String
    @State private var port = ""
    @State private var how = BlockRule.How.refuse
    @State private var answer = DNSRule.Answer.notFound
    @State private var addresses = ""
    @State private var problem: String?
    @State private var isBusy = false

    init(watch: NetworkWatch, editing: NetworkWatch.Editing, problem: String? = nil) {
        self.watch = watch; self.editing = editing; _problem = State(initialValue: problem)
        switch editing {
        case .block(let r, _): _host = State(initialValue: r.host); _port = State(initialValue: r.port.map(String.init) ?? ""); _how = State(initialValue: r.how ?? .refuse)
        case .dns(let r, _): _host = State(initialValue: r.name); _answer = State(initialValue: r.answer); _addresses = State(initialValue: (r.addresses ?? []).joined(separator: ", "))
        }
    }

    private var isNew: Bool { switch editing { case .block(_, let n), .dns(_, let n): n } }
    private var isReady: Bool { !host.trimmingCharacters(in: .whitespaces).isEmpty && !isBusy }

    var body: some View {
        Form {
            Section {
                switch editing {
                case .block: block
                case .dns: dns
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(hint).foregroundStyle(.secondary)
                    if let problem { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top) { Text(title).font(.headline).frame(maxWidth: .infinity).padding(.top, 12) }
        .safeAreaInset(edge: .bottom) {
            HStack {
                if isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button(tr("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? tr("Add") : tr("Save")) { save() }.keyboardShortcut(.defaultAction).disabled(!isReady)
            }.padding()
        }
        .frame(width: 460).fixedSize(horizontal: false, vertical: true)
    }

    private var title: String { switch editing { case .block: tr("Block a Host"); case .dns: tr("Answer Instead of DNS") } }
    private var hint: String {
        switch editing {
        case .block: tr("A name, *.example.com for everything under it, an address, or a network such as 10.0.0.0/8.")
        case .dns: tr("*.example.com is for everything under it.") + (answer == .addresses ? " " + tr("A server of HTTPS there needs a certificate that the machine trusts.") : "")
        }
    }

    @ViewBuilder private var block: some View {
        TextField(tr("Host"), text: $host, prompt: Text(verbatim: "api.example.com"))
        TextField(tr("Port"), text: $port, prompt: Text(tr("all")))
        Picker(tr("The application"), selection: $how) {
            Text(tr("is refused at once")).tag(BlockRule.How.refuse)
            Text(tr("waits for an answer that never comes")).tag(BlockRule.How.drop)
        }.pickerStyle(.radioGroup)
    }

    @ViewBuilder private var dns: some View {
        TextField(tr("Name"), text: $host, prompt: Text(verbatim: "api.example.com"))
        Picker(tr("Answer"), selection: $answer) {
            Text(tr("There is no such name")).tag(DNSRule.Answer.notFound)
            Text(tr("Refused")).tag(DNSRule.Answer.refused)
            Text(tr("No answer")).tag(DNSRule.Answer.none)
            Text(tr("Addresses")).tag(DNSRule.Answer.addresses)
        }.pickerStyle(.radioGroup)
        if answer == .addresses { TextField(tr("Addresses"), text: $addresses, prompt: Text(verbatim: "10.0.0.5, 10.0.0.6")) }
    }

    private func save() {
        guard let f = Self.change(editing, host: host, port: port, how: how, answer: answer, addresses: addresses) else { problem = tr("A port is a number from 1 to 65535."); return }
        isBusy = true; problem = nil
        Task { problem = await watch.change(f); isBusy = false; if problem == nil { dismiss() } }
    }

    /// Nil when the port is no number: that can't even be sent. All else is judged in the machine's own process.
    static func change(_ e: NetworkWatch.Editing, host: String, port: String = "", how: BlockRule.How = .refuse, answer: DNSRule.Answer = .notFound, addresses: String = "") -> ((NetworkRules) -> NetworkChange)? {
        func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        let host = clean(host).lowercased()
        switch e {
        case .block(let old, let isNew):
            let number = Int(clean(port))
            guard clean(port).isEmpty || number != nil else { return nil }
            let new = BlockRule(host: host, port: number, how: how)
            return { r in if isNew { var c = NetworkChange(); c.block = [new]; return c } else { return r.replacing(old, with: new) } }
        case .dns(let old, let isNew):
            let all = addresses.split { $0 == "," || $0 == ";" || $0.isWhitespace }.map(String.init), new = DNSRule(name: host, answer: answer, addresses: answer == .addresses ? all : nil)
            return { r in if isNew { var c = NetworkChange(); c.dns = [new]; return c } else { return r.replacing(old, with: new) } }
        }
    }
}
