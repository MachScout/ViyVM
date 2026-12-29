import Foundation
import ViyProtocol

/// One line of text for an element or an event, for the CLI and for models: much shorter than JSON.
extension ElementInfo {
    public var line: String {
        func short(_ s: String) -> String { let one = s.replacing("\n", with: "⏎"); return one.count > 80 ? one.prefix(80) + "…" : one }
        var out = "\(ref)\t" + String(repeating: "  ", count: min(100, max(0, depth))) + role
        if let n = name { out += " \"\(short(n))\"" }
        if let i = identifier { out += " #\(short(i))" }
        // After "label", for it is no name: it may be only the text beside it.
        if let l = label { out += " label \"\(short(l))\"" }
        switch value {
        case .string(let s): out += " = \"\(short(s))\""
        case .int(let i): out += " = \(i)"
        case .double(let d): out += " = \(d)"
        case .bool(let b): out += " = \(b)"
        default: break
        }
        if !states.isEmpty { out += " [\(states.joined(separator: " "))]" }
        if !actions.isEmpty { out += " (\(actions.joined(separator: " ")))" }
        if let f = frame { out += String(format: " %.0f,%.0f %.0f×%.0f", f.x, f.y, f.width, f.height) }
        return out
    }
}

extension ElementList {
    public var lines: [String] {
        var out: [String] = []
        if let w = window { out.append("\(w.id)  \(w.app.name)" + (w.title.map { "  \"\($0)\"" } ?? "")) } else if let a = app { out.append(a.name) }
        // Older guest tools leave the labels out.
        out += elements.labelled().map(\.line)
        if !truncated.isEmpty { out.append("incomplete, limited by: \(truncated.joined(separator: ", "))") }
        for a in unresponsive { out.append("does not answer: \(a.name)") }
        for f in floating ?? [] { out.append("above it:"); out += f.lines }
        return out
    }
}

extension String {
    /// A line of an element outside of a list, where the depth means nothing.
    public var told: String { split(separator: "\t", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ") }
}

extension VMEvent {
    public var line: String {
        var out = "\(ts.formatted(.iso8601.time(includingFractionalSeconds: true)))  \(event.type.rawValue)"
        if let w = event.window {
            out += "  \(w.id) \(w.app.name) \(Int(w.frame.x)),\(Int(w.frame.y)) \(Int(w.frame.width))×\(Int(w.frame.height))"
            if let t = w.title { out += "  \"\(t.prefix(80))\"" }
        } else if let a = event.app { out += "  \(a.name)" }
        if let f = event.from { out += "  from \(Int(f.x)),\(Int(f.y)) \(Int(f.width))×\(Int(f.height))" }
        if event.confirmed == false { out += "  unconfirmed" }
        if let d = event.details { out += "  \(d)" }
        return out + "  [\(event.source.rawValue)]"
    }
}

/// An image or a VM in the list.
public struct VMSummary: Codable, Sendable {
    public var name, kind, state: String
    public var udid, origin, os: String?
    public var error: ViyError?
    /// When its memory was saved, if it was.
    public var savedAt: Date?
    /// Where it lies, when VMs can be in more than one folder.
    public var folder: String?
    /// macOS is installed there, and a person still has to go through its first start.
    public var needsSetup: Bool?
    /// Of a VM that is still being made: what is done now, and how much of that, 0 to 1.
    public var stage: String?, progress: Double?
    /// Whether its guest tools have ever answered. Those that a person installed are only known once the VM has run with ViyVM.
    public enum Tools: String, Codable, Sendable { case installed, unknown }
    public var tools: Tools?
    /// Where an image was pushed to or pulled from.
    public var registry: RegistryMark?
    /// States of VMs that are known but can't be used.
    public static let away = "disconnected", nameTaken = "name_taken"
    /// Of an image: VMs can be made from it.
    public static let ready = "ready"
    public init(name: String, kind: String, state: String, udid: String? = nil, origin: String? = nil, os: String? = nil, savedAt: Date? = nil, folder: String? = nil, error: ViyError? = nil) {
        self.folder = folder; self.os = os; self.savedAt = savedAt; self.name = name; self.kind = kind; self.state = state; self.udid = udid; self.origin = origin; self.error = error
    }
}

extension Home {
    public func list() -> [VMSummary] {
        remember()
        return [Kind.images, .vms].flatMap { kind in
            names(kind).map { name in
                let word = kind == .vms ? "vm" : "image"
                do {
                    let b = try open(kind, name), s = kind == .vms ? state(name) : (.stopped, nil)
                    var out = VMSummary(name: name, kind: word, state: kind == .vms ? s.0.rawValue : VMSummary.ready,
                                     udid: MachineIdentity.udid(model: b.config.hardwareModel, identifier: b.config.machineIdentifier), origin: b.meta.origin, os: b.meta.os, savedAt: b.savedAt, folder: kind == .vms && !folders.isEmpty ? b.url.deletingLastPathComponent().path : nil, error: s.1)
                    out.needsSetup = b.meta.needsSetup; out.registry = b.meta.registry; out.tools = b.meta.hasTools ? .installed : .unknown
                    return out
                } catch { return VMSummary(name: name, kind: word, state: "broken", error: error as? ViyError) }
            }
        } + (folders.isEmpty ? [] : unusable())
    }
}

extension Rect { public var line: String { "\(Int(x)),\(Int(y)) \(Int(width))×\(Int(height))" } }

extension WindowInfo {
    public var line: String {
        var out = "\(id)  \(app.name)  \(frame.line)"
        if layer < -1_000_000 { out += "  on the desktop" } else if layer != 0 { out += "  layer \(layer)" }
        if let title { out += "  \"\(title.prefix(80))\"" }
        if let identifier { out += "  #\(identifier.prefix(80))" }
        if focused == true { out += "  focused" }
        if overlay == true { out += "  clear, over the whole screen" } else if onScreen == false { out += "  not on the screen" } else if let share, share < 1 {
            out += share == 0 ? "  covered" : "  visible \(max(1, Int(max(0, share) * 100))) %" + (visible.map { " at \($0.line)" } ?? "")
        }
        return out
    }
}

extension ContentChange {
    fileprivate func lines(_ limit: Int) -> [String] {
        let name = window.map { "\($0.id) \($0.app.name)" + ($0.title.map { t in t.isEmpty ? "" : " \"\(t.prefix(80))\"" } ?? "") } ?? app?.name ?? "?"
        var out = [new ? "contents of \(name):" : "in \(name):"]
        func add(_ mark: String, _ all: [String]) {
            out += all.prefix(limit).map { mark + $0 }
            if all.count > limit { out.append("\(mark)… \(all.count - limit) more") }
        }
        if new { add("", added.map(\.line)) } else {
            add("+ ", added.map(\.line)); add("- ", removed.map(\.line))
            add("~ ", changed.map { "\($0.after.line)   was \($0.before.told(besides: $0.after))" })
            if moved > 0 { out.append("\(moved) elements only moved") }
        }
        if !truncated.isEmpty { out.append("not all of it was read: \(truncated.joined(separator: ", "))") }
        return out
    }
}

extension ElementInfo {
    /// What was different before.
    fileprivate func told(besides now: ElementInfo) -> String {
        var out: [String] = []
        func text(_ v: JSONValue?) -> String {
            switch v {
            case .string(let s): "\"\(s.replacing("\n", with: "⏎").prefix(80))\""
            case .int(let i): "\(i)"
            case .double(let d): "\(d)"
            case .bool(let b): "\(b)"
            default: "nothing"
            }
        }
        if name != now.name { out.append("named \(text(name.map(JSONValue.string)))") }
        if value != now.value { out.append("= \(text(value))") }
        if states != now.states { out.append("[\(states.joined(separator: " "))]") }
        if actions != now.actions { out.append("(\(actions.joined(separator: " ")))") }
        if ref != now.ref { out.insert(ref, at: 0) }
        return out.joined(separator: " ")
    }
}

extension ScreenChanges {
    public var lines: [String] { lines(limit: 200) }
    public func lines(limit: Int) -> [String] {
        if isEmpty { return ["nothing changed"] }
        var out: [String] = []
        if first {
            out.append("first look: this is what is there now")
            if let a = activeApp { out.append("active: \(a.name)") }
        } else {
            if let seconds { out.append("changed after \(seconds) s") }
            if activeApp != nil || previousApp != nil { out.append("active: \(previousApp?.name ?? "none") → \(activeApp?.name ?? "none")") }
            func name(_ w: WindowInfo?) -> String { w.map { "\($0.id) \($0.app.name)" + ($0.title.map { " \"\($0.prefix(80))\"" } ?? "") } ?? "none" }
            if focused != nil || previousFocused != nil { out.append("focus: \(name(previousFocused)) → \(name(focused))") }
        }
        for w in windows {
            var line = first ? "  \(w.window.line)" : "\(w.kind.rawValue): \(w.window.line)"
            if let f = w.from { line += "  from \(f.line)" }
            if let t = w.oldTitle { line += "  was \"\(t.prefix(80))\"" }
            out.append(line)
        }
        for c in contents { out += c.lines(limit) }
        if !accessibility { out.append("without Accessibility only windows and applications are compared") }
        return out
    }
}

extension VMStatus {
    /// Without the windows of which nothing can be seen.
    public var withoutCovered: VMStatus {
        guard let windows else { return self }
        var s = self
        s.windows = windows.filter(\.isVisible); s.covered = windows.count - s.windows!.count
        return s
    }

    public var lines: [String] {
        var out = ["\(state.rawValue), screen \(Int(display.width))×\(Int(display.height))"]
        if state == .paused { out.append("it stands still, and so does its picture, until it is resumed") }
        if recovery == true { out.append("macOS Recovery: there are no guest tools here, only pictures, input by coordinates and waits for a text") }
        for (role, part) in guest.sorted(by: { $0.key < $1.key }) { out.append("guest tools: \(role) \(part.version), macOS \(part.os ?? "?")\(part.proven == false ? "; older ones, which can't prove that they are the real ones" : "")") }
        if let l = whoIsLoggedIn { out.append(l) }
        if let accessibility { out.append("Accessibility: \(accessibility ? "yes" : "no")") }
        if let ip { out.append("IP address: \(ip)\(ipSource == .leases ? ", as given by its Mac; the guest tools don't answer" : "")") }
        if let n = network { out.append("network under control: \(n.summary)") }
        if let updating { out.append("macOS is being updated: \(updating)") }
        if inputLost == true { out.append("the mouse does not reach it: stop it and start it again") }
        if let frozen { out.append(FrozenPictures.warning(frozen)) }
        if personInControl == true { out.append("a person controls it now: input, commands and copies to the VM are refused until control.released") }
        if let a = activeApp { out.append("active: \(a.name)") }
        if let apps { out.append("running: \(apps.map(\.name).joined(separator: ", "))") }
        if let r = recording { out.append("recording: \(r.path), " + (r.frames == 0 ? "waiting for the first picture" : "\(Int(r.seconds)) s")) }
        if windows?.isEmpty == false { out.append("windows, front to back:") }
        for w in windows ?? [] { out.append("  " + w.line) }
        if let covered, covered > 0 { out.append("  and \(covered) that others cover") }
        for (field, why) in unavailable.sorted(by: { $0.key < $1.key }) { out.append("no \(field): \(field == "windows" && loggedIn == false ? "nobody is logged in" : why)") }
        return out
    }

    /// Nil when it needs no word: somebody is logged in and the guest tools are there, or nobody asked.
    public var whoIsLoggedIn: String? {
        switch loggedIn {
        case false?: "nobody is logged in: macOS shows its login window, or is still starting"
        case true?: guest["session"] == nil ? "a user is logged in, but ViyGuestTools.app does not answer from their session" : nil
        case nil: unavailable["windows"] == nil || guest["session"] != nil ? nil : "whether somebody is logged in is not known: " + (guest.isEmpty ? "no guest tools are connected" : "the guest tools do not tell")
        }
    }

    /// The part of the screen a window covers.
    public func region(ofWindow id: String) throws -> Rect {
        guard let w = windows?.first(where: { $0.id == id }) else { throw ViyError(.windowNotFound, "There is no window \(id) on the screen.", hint: "See the windows in the state of the VM.") }
        let left = max(0, w.frame.x), top = max(0, w.frame.y)
        let right = min(display.width, w.frame.x + w.frame.width), bottom = min(display.height, w.frame.y + w.frame.height)
        guard right > left, bottom > top else { throw ViyError(.windowNotFound, "The window \(id) is outside the screen.") }
        return Rect(x: left, y: top, width: right - left, height: bottom - top)
    }
}
