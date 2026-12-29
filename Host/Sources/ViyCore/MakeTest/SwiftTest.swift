import Foundation
import ViyProtocol

/// Writes a test for `ViyTest`, in Swift. Everything that depends on the language is here; another language takes the same `TestDraft`.
public struct SwiftTest {
    private let draft: TestDraft
    /// Home folder of this Mac: paths in it are written without the name of the user.
    private let home: String
    private var lines: [String] = []
    /// Names that are taken, the window variables among them.
    private var names: Set<String> = ["vm"]
    private var windows: [(place: TestPlace, uses: Int, name: String?)] = []
    private var apps: [(app: TestApp, uses: Int, name: String?)] = []
    private var takesFiles = false

    public static func text(_ draft: TestDraft, home: String = NSHomeDirectory()) -> String {
        var s = SwiftTest(draft: draft, home: home)
        return s.file()
    }

    private init(draft: TestDraft, home: String) { self.draft = draft; self.home = home }

    // MARK: The file

    private mutating func file() -> String {
        count()
        let steps = draft.steps
        // What prepares the VM stands apart from what is tested, and so does what has to be so at the end.
        let setup = steps.prefix { s in switch s.act { case .install, .copy, .permission, .network, .conditions, .run, .start: true; default: false } }.count
        let end = steps.count - steps.reversed().prefix { if case .expect = $0.act { !$0.onlyWaits } else { false } }.count
        for (i, s) in steps.enumerated() {
            if i > 0, i == setup || i == end && end > setup + 1 { lines.append("") }
            // Names that the step needs are declared before it, and its comment stands right above it.
            let code = s.act.map { self.code($0, s.within) } ?? []
            if let note = s.note { lines += Self.comment(note, "// ") }
            lines += code
        }
        let (test, title) = Self.function(draft.name)
        var about = Self.comment("Made by `viy make-test`" + (draft.made > 0 ? " on \(Self.day(draft.made))" : "") + " from what \(draft.client?.hasPrefix("cli") == true ? "was done with `viy`" : "an agent did") in the VM"
            + (draft.vm.map { " \($0)" } ?? "") + (draft.os.map { " (macOS \($0))" } ?? "") + ".", "/// ")
        if draft.expectations == 0 { about += Self.comment("It checks nothing yet: it fails only when a step can't be done. Add at the end what has to be so.", "/// ") }
        if takesFiles { about += Self.comment("It takes files of this Mac; elsewhere their paths may be others.", "/// ") }
        if draft.image == nil { about += Self.comment("The journal does not say which image the VM was made from: put its name below.", "/// ") }
        let image = "vm(.fromEnvironment(default: \(Self.literal(draft.image ?? "image")))\(draft.network ? ", network: true" : ""))"
        return ((takesFiles ? ["import Foundation"] : []) + ["import Testing", "import ViyTest", ""] + about + ["@Suite(.\(image)) struct \(suite) {", "    let vm = VM.current", "",
                "    @Test\(title.map { "(\(Self.literal($0)))" } ?? "") func \(test)() async throws {"] + lines.map { $0.isEmpty ? "" : "        " + $0 } + ["    }", "}", ""]).joined(separator: "\n")
    }

    private var suite: String {
        var app: String?
        for s in draft.steps { if case .launch(let a)? = s.act { app = Self.word(a); break } }
        let word = app ?? apps.max { $0.uses < $1.uses }.map { Self.word($0.app) } ?? draft.steps.lazy.compactMap { if case .install(let p)? = $0.act { Self.word(p) } else { nil } }.first
        return (word.flatMap { Self.camel($0, upper: true) } ?? "Made") + "Tests"
    }

    private static func day(_ t: Double) -> String { Date(timeIntervalSince1970: t).formatted(.iso8601.year().month().day()) }

    // MARK: Variables

    /// How often each window and application is needed. Used twice they get a name.
    private mutating func count() {
        for act in draft.steps.compactMap(\.act) {
            for p in act.places {
                if let w = Self.window(p) {
                    if let i = windows.firstIndex(where: { $0.place == w }) { windows[i].uses += 1 } else { windows.append((w, 1, nil)) }
                } else if let a = p.app { use(a, 1) }
            }
            if case .expect(.app(let word, _)) = act { use(Self.app(word), 1) }
        }
        for w in windows { if let a = w.place.app { use(a, w.uses > 1 ? 1 : w.uses) } }
    }

    private mutating func use(_ a: TestApp, _ n: Int) {
        if let i = index(a) { apps[i].uses += n; apps[i].app = TestApp(id: apps[i].app.id ?? a.id, name: apps[i].app.name ?? a.name) } else { apps.append((a, n, nil)) }
    }
    private func index(_ a: TestApp) -> Int? { apps.firstIndex { have in [a.id, a.name].contains { $0.map(have.app.isCalled) == true } } }

    /// As somebody said it: a name, an identifier or a path.
    private static func app(_ word: String) -> TestApp {
        word.contains("/") ? TestApp(id: nil, name: URL(filePath: word).deletingPathExtension().lastPathComponent) : word.contains(".") ? TestApp(id: word, name: nil) : TestApp(id: nil, name: word)
    }

    /// The window that a place is in, or is.
    private static func window(_ p: TestPlace) -> TestPlace? {
        guard let w = p.window ?? (p.role == "Window" ? TestWindow(id: p.id, title: p.name, several: p.index != nil) : nil) else { return nil }
        return TestPlace(p.root, window: w, role: "Window", part: p.window == nil && p.part, index: p.window == nil ? p.index : nil)
    }

    private mutating func name(_ word: String?, else other: String) -> String {
        let base = word.flatMap { Self.camel($0, upper: false) }.flatMap { $0.count > 30 || Self.taken.contains($0) ? nil : $0 } ?? other
        var name = base, n = 2
        while !names.insert(name).inserted { name = "\(base)\(n)"; n += 1 }
        return name
    }

    private mutating func expression(_ a: TestApp) -> String {
        let plain = "vm.app(\(a.id.map { "id: \(Self.literal($0))" } ?? Self.literal(a.name ?? "")))"
        guard let i = index(a) else { return plain }
        if let name = apps[i].name { return name }
        guard apps[i].uses > 1 else { return plain }
        let name = name(Self.word(apps[i].app), else: "app")
        apps[i].name = name
        lines.append("let \(name) = \(plain)")
        return name
    }

    private mutating func root(_ p: TestPlace) -> String {
        switch p.root {
        case .screen: "vm"
        case .app(let a): expression(a)
        case .menuBar(let a): expression(a) + ".menuBar"
        }
    }

    private mutating func expression(window p: TestPlace) -> String {
        let i = windows.firstIndex { $0.place == p }
        if let i, let name = windows[i].name { return name }
        let w = p.window!, from = root(p)
        var plain = if let id = w.id { "\(from).window(id: \(Self.literal(id)))" } else if let t = w.title { "\(from).window(\(p.part ? "containing: " : "")\(Self.literal(t)))" } else if let t = w.text { "vm.dialog(containing: \(Self.literal(t)))" } else { "\(from).window()" }
        if let n = p.index, n > 0 { plain += "[\(n)]" } else if w.several { plain += ".first" }
        guard let i, windows[i].uses > 1 else { return plain }
        let only = windows.count { $0.uses > 1 } == 1, kind = w.id == nil && w.title == nil && w.text != nil ? "dialog" : "window"
        let word = (w.title ?? w.id).flatMap { Self.camel($0, upper: false) }
        let name = name(only ? nil : word.map { $0.lowercased().hasSuffix("window") ? $0 : $0 + "Window" }, else: kind)
        windows[i].name = name
        lines.append("let \(name) = \(plain)")
        return name
    }

    // MARK: Elements

    private static let methods = ["Button": "button", "CheckBox": "checkBox", "RadioButton": "radioButton", "PopUpButton": "popUpButton", "MenuItem": "menuItem", "TextField": "textField", "TextArea": "textArea", "Link": "link", "StaticText": "text", "Group": "group"]
    /// Roles that `element` takes by name; others are given as text.
    private static let roles = ["SecureTextField": ".secureTextField", "ComboBox": ".comboBox", "Image": ".image", "Slider": ".slider", "Menu": ".menu", "MenuButton": ".menuButton", "Toolbar": ".toolbar", "TabGroup": ".tabGroup", "Table": ".table",
                                "Outline": ".outline", "List": ".list", "Cell": ".cell", "Sheet": ".sheet", "ScrollArea": ".scrollArea", "WebArea": ".webArea", "Group": ".group"]

    private mutating func expression(_ p: TestPlace) -> String {
        let window = Self.window(p)
        var out = if let window { expression(window: window) } else { root(p) }
        if p.role == "Window" { return out }
        if let row = p.row { out += ".row(\(Self.literal(row)))" }
        if p.role == "Row" {
            if p.row == nil { out += p.id.map { ".element(.row, id: \(Self.literal($0)))" } ?? ".row(\(p.name.map { (p.part ? "containing: " : "") + Self.literal($0) } ?? ""))" }
        } else {
            let mark = p.id.map { "id: \(Self.literal($0))" }, name = p.name.map(Self.literal)
            if let role = p.role, let method = Self.methods[role], !(role == "Group" && p.part) {
                out += ".\(method)(\(mark ?? name.map { (p.part ? "containing: " : "") + $0 } ?? ""))"
            } else {
                let role = p.role.map { Self.roles[$0] ?? Self.literal($0) }
                out += ".element(\([role, mark ?? name.map { (p.part ? "containing: " : "name: ") + $0 }].compactMap { $0 }.joined(separator: ", ")))"
            }
        }
        return out + (p.index.map { $0 == 0 ? ".first" : "[\($0)]" } ?? "")
    }

    // MARK: Steps

    private mutating func code(_ act: TestAct, _ within: Double?) -> [String] {
        func time(_ word: String = "within", first: Bool = false) -> String { within.map { (first ? "" : ", ") + "\(word): \(Self.number($0))" } ?? "" }
        func line(_ s: String) -> [String] { ["try await " + s] }
        switch act {
        case .launch(let word):
            let call = "vm.launch(\(Self.literal(word)))"
            guard let i = index(Self.app(word)), apps[i].name == nil else { return line(call) }
            let name = name(Self.word(apps[i].app), else: "app")
            apps[i].name = name
            return ["let \(name) = try await \(call)"]
        case .install(let path): return line("vm.install(\(file(path)))")
        case .copy(let from, let to, let replace): return line("vm.copy(\(file(from)), to: \(Self.literal(to))\(replace ? ", replace: true" : ""))")
        case .permission(let kind, let app, let on): return line("vm.\(on ? "grant" : "revoke")(.\(kind), \(on ? "to" : "from"): \(Self.literal(app)))")
        case .network(let c): return network(c)
        case .conditions(let c): return conditions(c)
        case .click(let p, let how): return line("\(expression(p)).\(how == .left ? "click" : how == .double ? "doubleClick" : "rightClick")(\(time(first: true)))")
        case .clickAt(let x, let y): return line("vm.click(x: \(Self.number(x)), y: \(Self.number(y)))")
        case .drag(let a, let b):
            let from = expression(a), to = expression(b)
            return line("\(from).drag(to: \(to)\(time()))")
        case .press(let p): return line("\(expression(p)).press(\(time(first: true)))")
        case .set(let p, let v): return line("\(expression(p)).set(\(Self.value(v))\(time()))")
        case .enter(let text, let field, let paste):
            let call = "\(paste || !text.allSatisfy(\.isASCII) ? "paste" : "type")(\(Self.literal(text))"
            return line(field.map { "\(expression($0)).\(call)\(time()))" } ?? "vm.\(call))")
        case .credential(let account, let field, let into, let submit):
            let word = ["username", "email", "password"].contains(field) ? ".\(field)" : ".named(\(Self.literal(field)))", call = "typeCredential(\(Self.literal(account)), \(word)\(submit ? ", submit: true" : "")"
            return line(into.map { "\(expression($0)).\(call)\(time()))" } ?? "vm.\(call))")
        case .keys(let all): return line("vm.keys(\(all.map(Self.literal).joined(separator: ", ")))")
        case .chooseFile(let path): return line("vm.chooseFile(\(Self.literal(path))\(time()))")
        case .run(let c, let asRoot):
            let what = switch c {
            case .line(let l): Self.literal(l)
            case .program(let words): "program: \(Self.literal(words.first ?? "")), [\(words.dropFirst().map(Self.literal).joined(separator: ", "))]"
            }
            return ["#expect(try await vm.run(\(what)\(asRoot ? ", asRoot: true" : "")\(time("timeout"))).status == 0)"]
        case .start(let c, let id, let tellsEnd, let asRoot):
            let what = switch c { case .line(let l): l; case .program(let words): words.map(ShellLine.quoted).joined(separator: " ") }
            return ["#expect(try await vm.run(\(Self.literal("(\(what)\(tellsEnd ? "; touch \(Self.output(id)).done" : "")) > \(Self.output(id)).log 2>&1 &"))\(asRoot ? ", asRoot: true" : "")).status == 0)"]
        case .expect(let check): return line(self.check(check, time()))
        }
    }

    /// Where a command in the background writes; the number after the dash is another one in each run.
    private static func output(_ id: String) -> String { "/tmp/" + (id.split(separator: "-").first.map(String.init) ?? id) }

    private mutating func check(_ c: TestCheck, _ time: String) -> String {
        switch c {
        case .element(let p, let state):
            let what = switch state {
            case .exists: ".exists"
            case .gone: ".gone"
            case .focused: ".focused"
            case .value(let v): ".value(\(Self.value(v)))"
            case .containing(let s): ".value(containing: \(Self.literal(s)))"
            }
            return "\(expression(p)).expect(\(what)\(time))"
        case .window(let app, let title, let id, let gone): return expect("window", [("of", app), ("titled", title), ("id", id)], gone, time)
        case .app(let word, let state): return "\(expression(Self.app(word))).expect(.\(state)\(time))"
        case .text(let t, let r, let gone):
            let area = r.map { ", in: Rect(x: \(Self.number($0.x)), y: \(Self.number($0.y)), width: \(Self.number($0.width)), height: \(Self.number($0.height)))" } ?? "", what = ".text(\(Self.literal(t))\(area))"
            return "vm.expect(\(gone ? ".gone(\(what))" : what)\(time))"
        case .event(let type, let app, let title): return "vm.expect(.event(.\(type)\(Self.arguments([("app", app), ("titled", title)]).map { ", " + $0 }.joined()))\(time))"
        case .connection(let host): return "vm.expect(.connection(to: \(Self.literal(host)))\(time))"
        case .lookup(let host): return "vm.expect(.lookup(\(Self.literal(host)))\(time))"
        case .file(let path, let gone): return "vm.expect(run: \(Self.literal("test \(gone ? "! " : "")-e \(ShellLine.quoted(path))"))\(time))"
        case .command(let line, let output): return "vm.expect(run: \(Self.literal(line))\(output.map { ", output: \(Self.literal($0))" } ?? "")\(time))"
        case .ended(let id): return "vm.expect(run: \(Self.literal("test -e \(Self.output(id)).done"))\(time))"
        case .wrote(let id, let text): return "vm.expect(run: \(Self.literal("grep -qiF -- \(ShellLine.quoted(text)) \(Self.output(id)).log"))\(time))"
        }
    }

    private func expect(_ what: String, _ arguments: [(String, String?)], _ gone: Bool, _ time: String) -> String {
        let c = ".\(what)(\(Self.arguments(arguments).joined(separator: ", ")))"
        return "vm.expect(\(gone ? ".gone(\(c))" : c)\(time))"
    }
    private static func arguments(_ all: [(String, String?)]) -> [String] { all.compactMap { name, v in v.map { "\(name): \(literal($0))" } } }

    private func network(_ c: NetworkChange) -> [String] {
        var out: [String] = [], rules: [String] = []
        func call(_ s: String) { out.append("try await vm.network.\(s)") }
        if c.reset == true { call("reset()") }
        if let gone = c.remove, !gone.isEmpty { call("allow(\(gone.map(Self.literal).joined(separator: ", ")))") }
        if let p = c.preset { rules.append(".preset(.\(p))") }
        if let off = c.offline { rules.append(off ? ".offline" : ".online") }
        if let d = c.delay { rules.append(".delay(\(Self.number(d)))") }
        if let l = c.loss { rules.append(".loss(\(Self.number(l)))") }
        if c.down != nil || c.up != nil { rules.append(".bandwidth(\([c.down.map { "down: \($0)" }, c.up.map { "up: \($0)" }].compactMap { $0 }.joined(separator: ", ")))") }
        if !rules.isEmpty { call("set(\(rules.joined(separator: ", ")))") }
        for b in c.block ?? [] { call("block(\(Self.literal(b.host))\(b.port.map { ", port: \($0)" } ?? "")\(b.how == .drop ? ", how: .drop" : ""))") }
        for d in c.dns ?? [] { call("dns(\(Self.literal(d.name)), .\(d.answer)\(d.answer == .addresses ? "([\((d.addresses ?? []).map(Self.literal).joined(separator: ", "))])" : ""))") }
        let rest = [c.dnsDelay.map { "answers of DNS \(Self.number($0)) ms later" }, c.dnsLoss.map { "\(Self.number($0)) % of the questions to DNS lost" }, c.forcePlainDNS.map { "encrypted DNS \($0 ? "closed" : "open")" }].compactMap { $0 }
        if !rest.isEmpty { out += Self.comment("The agent also set: \(rest.joined(separator: ", ")). The library has nothing for that.", "// ") }
        return out
    }

    private func conditions(_ c: ConditionChange) -> [String] {
        func on(_ name: String, _ b: Bool?) -> String? { b.map { ".\(name)(\($0 ? "" : "false"))" } }
        // One of the two restarts macOS for both.
        let everywhere = c.restart == true ? ", everywhere: true" : ""
        let set = [c.language.map { ".language(\(Self.literal($0))\(everywhere))" }, c.region.map { ".region(\(Self.literal($0))\(c.language == nil ? everywhere : ""))" },
                   c.timeZone.map { ".timeZone(\(Self.literal($0)))" }, c.time.map { ".time(\(Self.literal($0)))" }, c.freeSpace.map { ".freeSpace(megabytes: \(($0.bytes + 999_999) / 1_000_000))" },
                   c.appearance.map { ".appearance(.\($0))" }, c.accent.map { ".accent(.\($0))" }, c.textCorrections.map { ".textCorrections(\($0))" }, on("moreContrast", c.moreContrast), on("lessMotion", c.lessMotion), on("lessTransparency", c.lessTransparency),
                   c.textSize.map { ".textSize(.\($0))" }].compactMap { $0 }
        return (c.reset == true ? ["try await vm.conditions.reset()"] : []) + (set.isEmpty ? [] : ["try await vm.conditions.set(\(set.joined(separator: ", ")))"])
    }

    /// A file of this Mac.
    private mutating func file(_ path: String) -> String {
        takesFiles = true
        return path.hasPrefix(home + "/") ? "URL.homeDirectory.appending(path: \(Self.literal(String(path.dropFirst(home.count + 1)))))" : "URL(filePath: \(Self.literal(path)))"
    }

    // MARK: Words of Swift

    static func literal(_ s: String) -> String {
        // Those that can't be seen, such as marks of direction and spaces of no width.
        func hidden(_ u: Unicode.Scalar) -> Bool { u.value < 32 || u.value == 127 || u.properties.generalCategory == .format && u.value != 0x200D || [0x2028, 0x2029].contains(u.value) }
        // All of it goes by scalars, as the compiler reads it: for Swift a quote with a mark at it is another Character than a quote.
        let all = s.unicodeScalars, marks: Set<Unicode.Scalar> = ["\"", "\\"]
        // Quotes and backslashes read better as they are, when nothing else has to be escaped.
        if all.contains(where: marks.contains), !zip(all, all.dropFirst()).contains(where: { marks.contains($0) && $1 == "#" }), !all.contains(where: hidden) { return "#\"\(s)\"#" }
        var out = "\""
        for u in all {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case _ where hidden(u): out += "\\u{\(String(u.value, radix: 16))}"
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }

    private static func number(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e15 ? "\(Int(v))" : "\(v)" }

    private static func value(_ v: JSONValue) -> String {
        switch v {
        case .bool(let b): "\(b)"
        case .int(let n): "\(n)"
        case .double(let n): number(n)
        case .string(let s): literal(s)
        case .null, .array, .object: "\"\""
        }
    }

    private static func comment(_ text: String, _ mark: String) -> [String] {
        var out: [String] = [], line = ""
        for w in text.split(whereSeparator: \.isWhitespace) {
            if !line.isEmpty, line.count + w.count > 120 { out.append(mark + line); line = "" }
            line += (line.isEmpty ? "" : " ") + w
        }
        return out + [mark + line]
    }

    /// The name of an application, or the last word of its identifier.
    private static func word(_ a: TestApp) -> String { a.name ?? a.id?.split(separator: ".").last.map(String.init) ?? "app" }
    private static func word(_ said: String) -> String { word(app(said)) }

    /// A name as Swift writes it; nil when nothing in it can be one.
    private static func camel(_ s: String, upper: Bool) -> String? {
        // With letters of another alphabet a name would lose a part of itself.
        guard !s.contains(where: { $0.isLetter && !$0.isASCII }) else { return nil }
        let words = s.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
        guard let first = words.first, first.first!.isLetter else { return nil }
        let start = upper ? first.prefix(1).uppercased() + first.dropFirst() : lower(first)
        return start + words.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }
    /// `TextEdit` is `textEdit`, `VLC` is `vlc`, `URLTool` is `urlTool`.
    private static func lower(_ s: String) -> String {
        let caps = s.prefix { $0.isUppercase }.count
        let n = caps == s.count || caps < 2 ? caps : s[s.index(s.startIndex, offsetBy: caps)].isLetter ? caps - 1 : caps
        return s.prefix(n).lowercased() + s.dropFirst(n)
    }

    /// Name of the function, and the words of the test when they can't be a name.
    private static func function(_ name: String) -> (String, title: String?) {
        guard let f = camel(name, upper: false), f.count <= 80 else { return ("works", name.isEmpty ? nil : name) }
        return (taken.contains(f) ? "`\(f)`" : f, nil)
    }

    private static let taken: Set = ["vm", "as", "associatedtype", "break", "case", "catch", "class", "continue", "default", "defer", "deinit", "do", "else", "enum", "extension", "fallthrough", "false", "fileprivate", "for", "func", "guard", "if",
                                     "import", "in", "init", "inout", "internal", "is", "let", "nil", "operator", "precedencegroup", "private", "protocol", "public", "repeat", "rethrows", "return", "self", "static", "struct", "subscript",
                                     "super", "switch", "throw", "throws", "true", "try", "typealias", "var", "where", "while", "await"]
}
