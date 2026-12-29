import ApplicationServices
import Foundation
import ViyGuestCore
import ViyProtocol

/// An element of a running application.
struct Element: AXNode, @unchecked Sendable {
    let raw: AXUIElement
    init(_ raw: AXUIElement) { self.raw = raw }
    init(pid: Int32) { raw = AXUIElementCreateApplication(pid) }
    static func == (a: Element, b: Element) -> Bool { CFEqual(a.raw, b.raw) }
    func hash(into h: inout Hasher) { h.combine(CFHash(raw)) }

    /// How long any application may take for one answer.
    static func setTimeout() { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25) }

    private func check(_ e: AXError) throws {
        switch e {
        case .success: return
        // The same code for an application that is slow and for one that has quit.
        case .cannotComplete: throw pid.map { kill($0, 0) == 0 || errno != ESRCH } ?? true ? AXFailure.timeout : AXFailure.gone
        case .invalidUIElement: throw AXFailure.gone
        case .attributeUnsupported, .actionUnsupported, .noValue, .notImplemented, .parameterizedAttributeUnsupported, .notificationUnsupported: throw AXFailure.unsupported
        default: throw AXFailure.other(e.rawValue)
        }
    }

    /// Nil for an attribute that the element does not have.
    func read(_ name: String) throws -> CFTypeRef? {
        var v: CFTypeRef?
        do { try check(AXUIElementCopyAttributeValue(raw, name as CFString, &v)) } catch AXFailure.unsupported { return nil }
        return v
    }
    func element(_ name: String) throws -> Element? { try read(name).flatMap(Self.element) }
    func elements(_ name: String) throws -> [Element]? { (try read(name) as? [AnyObject])?.compactMap(Self.element) }
    private static func element(_ v: CFTypeRef) -> Element? { CFGetTypeID(v) == AXUIElementGetTypeID() ? Element(v as! AXUIElement) : nil }

    var pid: Int32? { var p: pid_t = 0; return AXUIElementGetPid(raw, &p) == .success ? p : nil }

    private static let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute,
                                kAXIdentifierAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXSelectedAttribute, kAXExpandedAttribute, "AXFrame"]

    private static let titlesHoldContent = ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 14

    func facts() throws -> AXFacts {
        var out: CFArray?
        try check(AXUIElementCopyMultipleAttributeValues(raw, Self.names as CFArray, [], &out))
        guard let v = out as? [AnyObject], v.count == Self.names.count else { throw AXFailure.other(0) }
        guard let role = v[0] as? String else {
            var e = AXError.success
            if CFGetTypeID(v[0]) == AXValueGetTypeID(), AXValueGetValue(v[0] as! AXValue, .axError, &e) { try check(e) }
            throw AXFailure.unsupported
        }
        var f = AXFacts(role: role, subrole: v[1] as? String, title: v[2] as? String, identifier: v[6] as? String)
        f.description = v[3] as? String; f.placeholder = v[4] as? String; f.help = v[5] as? String
        f.enabled = v[7] as? Bool ?? true; f.focused = v[8] as? Bool ?? false; f.selected = v[9] as? Bool ?? false; f.expanded = v[10] as? Bool
        f.frame = Self.rect(v[11])
        if Self.titlesHoldContent { f.takeContentOutOfTitle(titleAndValue) }
        return f
    }

    private func titleAndValue() -> (title: String, value: JSONValue)? {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(raw, [kAXTitleAttribute, kAXValueAttribute] as CFArray, [], &out) == .success,
              let v = out as? [AnyObject], v.count == 2, let title = v[0] as? String, let value = Self.json(v[1]) else { return nil }
        return (title, value)
    }

    static func rect(_ v: AnyObject) -> Rect? {
        var r = CGRect.zero
        guard CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetValue(v as! AXValue, .cgRect, &r), !r.isNull, !r.isInfinite else { return nil }
        return Rect(x: r.minX, y: r.minY, width: r.width, height: r.height)
    }

    func value() throws -> JSONValue? { try read(kAXValueAttribute).flatMap(Self.json) }

    private static func json(_ v: CFTypeRef) -> JSONValue? {
        switch CFGetTypeID(v) {
        case CFStringGetTypeID(): return .string(v as! String)
        case CFAttributedStringGetTypeID(): return .string((v as! NSAttributedString).string)
        case CFBooleanGetTypeID(): return .bool(v as! Bool)
        case CFNumberGetTypeID():
            let n = v as! NSNumber
            if let i = Int64(exactly: n) { return .int(i) }
            return n.doubleValue.isFinite ? .double(n.doubleValue) : nil
        case CFDateGetTypeID(): return .string((v as! Date).formatted(.iso8601))
        case CFURLGetTypeID(): return .string((v as! URL).absoluteString)
        default: return nil
        }
    }

    func canSetValue() throws -> Bool {
        var b: DarwinBoolean = false
        try check(AXUIElementIsAttributeSettable(raw, kAXValueAttribute as CFString, &b))
        return b.boolValue
    }

    func actionNames() throws -> [String] {
        var names: CFArray?
        try check(AXUIElementCopyActionNames(raw, &names))
        return names as? [String] ?? []
    }

    func children(_ f: AXFacts) throws -> [Element] {
        switch f.role {
        case "AXTable", "AXOutline":
            // Tables may have a million rows, and give their columns as children too.
            if let rows = try elements(kAXVisibleRowsAttribute) { return [try element(kAXHeaderAttribute)].compactMap { $0 } + rows }
        case "AXList", "AXCollection":
            if let visible = try elements(kAXVisibleChildrenAttribute), !visible.isEmpty { return visible }
        default: break
        }
        return try elements(kAXChildrenAttribute) ?? []
    }

    func label() throws -> String? {
        guard let title = try element(kAXTitleUIElementAttribute) else { return nil }
        // Older Safari gives a label whose text is one level deeper, maybe after the control itself. What stands in a field is no name,
        // and that of a password is not even asked for.
        for e in [title] + (try title.elements(kAXChildrenAttribute) ?? []).prefix(4).filter({ $0 != self && (try? $0.facts().isText) != true }) {
            if case .string(let s)? = try e.value(), !s.isEmpty { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let s = try e.read(kAXTitleAttribute) as? String, !s.isEmpty { return s }
        }
        return nil
    }

    func perform(_ action: String) throws { try check(AXUIElementPerformAction(raw, action as CFString)) }

    func set(value: JSONValue) throws {
        // Checkboxes and sliders want the type they give; text wants text.
        let old = try read(kAXValueAttribute), new: CFTypeRef
        switch value {
        case .string(let s):
            guard old.map({ CFGetTypeID($0) != CFNumberGetTypeID() }) ?? true else { throw ViyError(.badRequest, "This element takes a number.") }
            new = s as CFString
        case .int(let i): new = old.map { CFGetTypeID($0) == CFStringGetTypeID() } == true ? "\(i)" as CFString : i as CFNumber
        case .double(let d): new = old.map { CFGetTypeID($0) == CFStringGetTypeID() } == true ? "\(d)" as CFString : d as CFNumber
        case .bool(let b): new = (b ? 1 : 0) as CFNumber
        default: throw ViyError(.badRequest, "The value must be text, a number or true/false.")
        }
        try check(AXUIElementSetAttributeValue(raw, kAXValueAttribute as CFString, new))
    }

    func focus() throws { try check(AXUIElementSetAttributeValue(raw, kAXFocusedAttribute as CFString, kCFBooleanTrue)) }

    func related(_ attribute: String) throws -> Element? { try element(attribute) }

    func pageAddress() throws -> String? {
        try Self.pageAddress(role: read(kAXRoleAttribute) as? String) {
            guard let v = try read(kAXURLAttribute), CFGetTypeID(v) == CFURLGetTypeID() else { return nil }
            return (v as! URL).absoluteString
        }
    }

    /// As from a mouse, so it goes to the window that lies on top there, which has to be one of this application.
    func wheel(at p: (x: Double, y: Double), by d: (x: Double, y: Double)) throws -> Bool {
        guard let top = Windows.map().first(where: { $0.overlay != true && p.x >= $0.frame.x && p.y >= $0.frame.y && p.x < $0.frame.maxX && p.y < $0.frame.maxY }), top.app.pid == pid,
              let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(max(-3000, min(3000, d.y))), wheel2: Int32(max(-3000, min(3000, d.x))), wheel3: 0) else { return false }
        e.location = CGPoint(x: p.x, y: p.y)
        e.post(tap: .cghidEventTap)
        return true
    }

    /// The menu or window of this application that lies under a point; the innermost of menus inside menus.
    func holder(at x: Double, _ y: Double) throws -> Element? {
        var hit: AXUIElement?
        do { try check(AXUIElementCopyElementAtPosition(raw, Float(x), Float(y), &hit)) } catch AXFailure.unsupported { return nil }
        var e = hit.map(Element.init)
        for _ in 0..<60 {
            guard let now = e else { return nil }
            switch try now.read(kAXRoleAttribute) as? String {
            case kAXMenuRole, kAXWindowRole, kAXSheetRole: return now
            case kAXApplicationRole: return nil
            default:
                let up = try now.element(kAXParentAttribute)
                // Some panels are no window for Accessibility: the topmost thing in them stands for it.
                guard let up, try up.read(kAXRoleAttribute) as? String != kAXApplicationRole else { return now }
                e = up
            }
        }
        return nil
    }

    /// Number of a window in the window list, from a private call; nil when there is none.
    var windowNumber: UInt32? {
        typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
        enum Private { static let getWindow = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow").map { unsafeBitCast($0, to: GetWindow.self) } }
        var n: UInt32 = 0
        return Private.getWindow?(raw, &n) == .success && n != 0 ? n : nil
    }
}
