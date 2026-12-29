import ViyProtocol

/// Elements as the guest gave them, parents before children, with who is inside whom.
public struct ElementTree: Sendable {
    public let elements: [ElementInfo]
    private let ends: [Int]

    public init(_ elements: [ElementInfo]) {
        self.elements = elements
        var ends = Array(repeating: elements.count, count: elements.count), open: [Int] = []
        for (i, e) in elements.enumerated() {
            while let last = open.last, elements[last].depth >= e.depth { ends[last] = i; open.removeLast() }
            open.append(i)
        }
        self.ends = ends
    }

    public func inside(_ i: Int?) -> Range<Int> { i.map { $0 + 1..<ends[$0] } ?? elements.indices }
    /// Outermost first.
    public func around(_ i: Int) -> [ElementInfo] { elements[..<i].indices.filter { ends[$0] > i }.map { elements[$0] } }
}

extension ElementTree {
    /// For an item of an open menu that is longer than its place. Where such a menu goes on it has an arrow at the edge, and what is behind that or
    /// further out can't be clicked. Tells a point in the menu for the wheel, and how far the item is from there; above zero it is below.
    public func hiddenInMenu(_ i: Int) -> (x: Double, y: Double, by: Double)? {
        guard let f = elements[i].frame, let m = elements[..<i].indices.last(where: { elements[$0].role == "Menu" && inside($0).contains(i) }),
              let menu = elements[m].frame, menu.height > 0, menu.width > 0 else { return nil }
        let items = inside(m).filter { elements[$0].depth == elements[m].depth + 1 }.compactMap { elements[$0].frame }.filter { $0.height > 0 }
        let top = menu.y + (items.contains { $0.y < menu.y - 1 } ? Self.menuArrow : 0), bottom = menu.maxY - (items.contains { $0.maxY > menu.maxY + 1 } ? Self.menuArrow : 0)
        guard f.y < top - 1 || f.maxY > bottom + 1, bottom > top else { return nil }
        let middle = (top + bottom) / 2
        return (menu.x + menu.width / 2, middle, f.y + f.height / 2 - middle)
    }
    /// As high as an item: 22 up to macOS 15, 24 from 26 on.
    private static let menuArrow = 24.0
}

/// Where a person could click an element. `around` is what it lies in, outermost first.
extension ElementInfo {
    private static let windows: Set<String> = ["Window", "Sheet", "Drawer"]
    public var isWindow: Bool { Self.windows.contains(role) }

    /// The box of a check box or radio button with words. Clicks on the box and the words count, but not on the rest of the frame, and
    /// that is often where its middle is. Switches, tabs and the parts of a segmented control are higher or not that wide, and take
    /// clicks everywhere.
    private var box: (x: Double, y: Double)? {
        guard let f = frame, role == "RadioButton" || role == "CheckBox", subrole != "Switch", subrole != "TabButton", f.height <= 22, f.width > f.height * 3 else { return nil }
        return (f.x + f.height / 2, f.y + f.height / 2)
    }

    /// The middle of what the screen, its window and scroll areas leave to be seen, or the box in front of its words.
    public func visiblePoint(in around: [ElementInfo], on screen: Rect? = nil) -> (x: Double, y: Double)? {
        guard var r = frame else { return nil }
        /// False when nothing is left.
        func cut(to b: Rect) -> Bool {
            let x = max(r.x, b.x), y = max(r.y, b.y)
            r = Rect(x: x, y: y, width: min(r.x + r.width, b.x + b.width) - x, height: min(r.y + r.height, b.y + b.height) - y)
            return r.width >= 1 && r.height >= 1
        }
        if let screen, !cut(to: screen) { return nil }
        // An open menu hangs from its button and lies outside of the window and the scroll areas that the button is in. A sheet may be
        // larger than its window.
        for a in around[(around.lastIndex { $0.role == "Menu" || $0.role == "Popover" || $0.role == "Sheet" } ?? around.startIndex)...] where a.role == "ScrollArea" || a.isWindow {
            guard let b = a.frame, b.width > 0, b.height > 0 else { continue }
            if !cut(to: b) { return nil }
        }
        if let b = box, b.x >= r.x, b.x < r.x + r.width, b.y >= r.y, b.y < r.y + r.height { return b }
        return (r.x + r.width / 2, r.y + r.height / 2)
    }

    public enum Cover: Equatable, Sendable { case none, window(WindowInfo), noWindow }

    /// What lies over it at a point. `windows` are front to back.
    public func cover(at p: (x: Double, y: Double), in around: [ElementInfo], _ windows: [WindowInfo]) -> Cover {
        func isThere(_ w: WindowInfo) -> Bool { w.onScreen != false && w.overlay != true && w.frame.contains(p) }
        // Menus and popovers have windows of their own, with a rim that Accessibility does not count.
        let own = (around + [self]).last { $0.isWindow || $0.role == "Menu" || $0.role == "Popover" }, frame = own?.isWindow == true ? own?.frame : nil
        func same(_ a: Rect) -> Bool { frame.map { abs(a.x - $0.x) <= 2 && abs(a.y - $0.y) <= 2 && abs(a.width - $0.width) <= 2 && abs(a.height - $0.height) <= 2 } == true }
        // A notification lies in a clear window over the whole screen, which lets clicks through only where it has nothing. An application over the
        // whole screen has the same frame, and may be in another space.
        if own?.subrole != "StandardWindow", !windows.contains(where: { $0.onScreen != false && $0.overlay != true && same($0.frame) }),
           let i = windows.firstIndex(where: { $0.onScreen != false && $0.overlay == true && same($0.frame) }) {
            return windows[..<i].first(where: isThere).map(Cover.window) ?? .none
        }
        let there = windows.filter(isThere)
        guard let top = there.first else { return .noWindow }
        if frame == nil || same(top.frame) { return .none }
        // Where no window has this frame, the list can't tell which one it is.
        return there.contains { same($0.frame) } ? .window(top) : .none
    }
}

extension Rect {
    public func contains(_ p: (x: Double, y: Double)) -> Bool { p.x >= x && p.y >= y && p.x < x + width && p.y < y + height }
}
