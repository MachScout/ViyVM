"""Elements of one look, with who is inside whom, what belongs to whom and what can be clicked.

The rules are those of ``ElementTree`` in ViyCore and ``labelled`` in ViyProtocol. ``Shared/Samples`` holds both to one behavior.
"""
from __future__ import annotations

from dataclasses import replace
from typing import Dict, List, NamedTuple, Optional, Sequence, Tuple, Union

from ._types import ElementInfo, Rect, WindowInfo

__tracebackhide__ = True


class Tree:
    """Elements as the guest gave them, parents before children."""

    def __init__(self, elements: Sequence[ElementInfo]) -> None:
        self.elements = list(elements)
        self.ends = [len(self.elements)] * len(self.elements)
        around: List[int] = []
        for i, e in enumerate(self.elements):
            while around and self.elements[around[-1]].depth >= e.depth:
                self.ends[around.pop()] = i
            around.append(i)

    def inside(self, i: Optional[int]) -> range:
        return range(len(self.elements)) if i is None else range(i + 1, self.ends[i])

    def around(self, i: int) -> List[ElementInfo]:
        """Outermost first."""
        return [self.elements[n] for n in range(i) if self.ends[n] > i]

    def is_hidden_in_menu(self, i: int) -> bool:
        """An item of an open menu that is longer than its place, beyond its edge or behind the arrow there."""
        f = self.elements[i].frame
        m = next((n for n in range(i - 1, -1, -1) if self.elements[n].role == "Menu" and self.ends[n] > i), None)
        if f is None or m is None:
            return False
        menu, depth = self.elements[m].frame, self.elements[m].depth + 1
        if menu is None or menu.height <= 0 or menu.width <= 0:
            return False
        items = [e.frame for e in (self.elements[n] for n in self.inside(m)) if e.depth == depth and e.frame is not None and e.frame.height > 0]
        top = menu.y + (_MENU_ARROW if any(o.y < menu.y - 1 for o in items) else 0)
        bottom = menu.max_y - (_MENU_ARROW if any(o.max_y > menu.max_y + 1 for o in items) else 0)
        return (f.y < top - 1 or f.max_y > bottom + 1) and bottom > top


#: As high as an item: 22 up to macOS 15, 24 from 26 on.
_MENU_ARROW = 24.0


def visible_point(e: ElementInfo, around: Sequence[ElementInfo], screen: Optional[Rect]) -> Optional[Tuple[float, float]]:
    """The middle of what the screen, its window and scroll areas leave to be seen, or the box in front of its words."""
    r = e.frame
    if r is None:
        return None
    # An open menu lies outside of the window and the scroll areas that its button is in, and a sheet may be larger than its window.
    start = max((n for n, a in enumerate(around) if a.role in ("Menu", "Popover", "Sheet")), default=0)
    edges = [screen] if screen else []
    edges += [a.frame for a in around[start:] if (a.role == "ScrollArea" or a.is_window) and a.frame is not None and a.frame.width > 0 and a.frame.height > 0]
    for b in edges:
        x, y = max(r.x, b.x), max(r.y, b.y)
        r = Rect(x, y, min(r.max_x, b.max_x) - x, min(r.max_y, b.max_y) - y)
        if r.width < 1 or r.height < 1:
            return None
    box = _box(e)
    return box if box and r.contains(*box) else (r.x + r.width / 2, r.y + r.height / 2)


def _box(e: ElementInfo) -> Optional[Tuple[float, float]]:
    """The box of a check box or radio button with words: only it and the words take clicks, and the middle of the frame is often neither."""
    f = e.frame
    if f is None or e.role not in ("RadioButton", "CheckBox") or e.subrole in ("Switch", "TabButton") or f.height > 22 or f.width <= f.height * 3:
        return None
    return f.x + f.height / 2, f.y + f.height / 2


def cover(e: ElementInfo, at: Tuple[float, float], around: Sequence[ElementInfo], windows: Sequence[WindowInfo]) -> Union[None, str, WindowInfo]:
    """What lies over it at a point: a window, ``"no window"``, or None for nothing. ``windows`` are front to back."""
    seen = [w for w in windows if w.on_screen is not False]
    # Menus and popovers have windows of their own, with a rim that Accessibility does not count.
    own = next((a for a in reversed([*around, e]) if a.is_window or a.role in ("Menu", "Popover")), None)
    frame = own.frame if own is not None and own.is_window else None
    same = [w for w in seen if frame is not None and w.frame.is_about(frame)]
    if own is not None and own.subrole != "StandardWindow" and same and all(w.overlay for w in same):
        # A notification lies in a clear window over the whole screen, which lets clicks through only where it has nothing. An application over
        # the whole screen has the same frame, and may be in another space.
        return next((w for w in seen[: seen.index(same[0])] if not w.overlay and w.frame.contains(*at)), None)
    there = [w for w in seen if not w.overlay and w.frame.contains(*at)]
    if not there:
        return "no window"
    if frame is None or there[0].frame.is_about(frame):
        return None
    # Where no window has this frame, the list can't tell which one it is.
    return there[0] if any(w in there for w in same) else None


_LABELLED = {"CheckBox", "RadioButton", "PopUpButton", "TextField", "SecureTextField", "ComboBox"}
#: What holds things together that belong together: a text outside of it says nothing about a control in it.
_HOLDERS = {"Window", "Sheet", "Drawer", "Popover", "ScrollArea", "Row", "Menu", "TabGroup", "WebArea"}
#: Lies between a control and a text without coming between them.
_BACKGROUND = {"Image", "Cell", "Column", "Group", "Splitter", "ScrollBar", "Table", "Outline", "List"}
#: A button of this kind has its text right after it.
_BESIDE = 14


class _Near(NamedTuple):
    index: int
    gap: float


def _is_text(e: ElementInfo) -> bool:
    return e.role == "StaticText" or (e.role == "TextField" and "set_value" not in e.actions and "secure" not in e.states)


def _text(e: ElementInfo) -> Optional[str]:
    s = (e.text if e.text is not None else e.name or "").strip()
    return s or None


def _has_area(e: ElementInfo) -> bool:
    return e.frame is not None and e.frame.width * e.frame.height > 0


def _needs(e: ElementInfo) -> bool:
    return (e.role in _LABELLED or e.is_switch) and not e.name and e.label is None and not _is_text(e) and _has_area(e)


def labelled(all_: Sequence[ElementInfo]) -> List[ElementInfo]:
    """Fills in ``label`` for controls without a name from the text on the same line, and leaves it out where that is not clear."""
    out = list(all_)
    wanting = [i for i, e in enumerate(all_) if _needs(e)]
    if not wanting:
        return out
    around: List[Tuple[int, int]] = []
    home: List[int] = []
    rows: Dict[int, List[int]] = {}
    for i, e in enumerate(all_):
        while around and around[-1][0] >= e.depth:
            around.pop()
        home.append(next((n for _, n in reversed(around) if all_[n].role in _HOLDERS), -1))
        around.append((e.depth, i))
        # Only what can come beside a control: its own parts, such as the text in a pop-up button, are inside of it.
        if _has_area(e) and e.role not in _HOLDERS and e.role not in _BACKGROUND and (not _is_text(e) or _text(e)):
            rows.setdefault(home[i], []).append(i)

    def neighbour(i: int, right: bool) -> Optional[_Near]:
        """The nearest on one side, and the space between. Of a title with a smaller text under it the title."""
        f, there = all_[i].frame, []
        assert f is not None
        for j in rows.get(home[i], ()):
            o = all_[j].frame
            assert o is not None
            if j == i or min(f.max_y, o.max_y) - max(f.y, o.y) < min(f.height, o.height) / 4:
                continue
            gap = o.x - f.max_x if right else f.x - o.max_x
            if gap >= -2:
                there.append((_Near(j, gap), o))
        if not there:
            return None
        nearest, place = min(there, key=lambda t: t[0].gap)
        if not _is_text(all_[nearest.index]):
            return nearest
        top = min(((n, o) for n, o in there if _is_text(all_[n.index]) and abs(o.x - place.x) <= 4), key=lambda t: t[1].y)
        return _Near(top[0].index, nearest.gap)

    def is_button(e: ElementInfo) -> bool:
        return e.role in ("CheckBox", "RadioButton") or e.is_switch

    def near(i: int, right: bool) -> Optional[_Near]:
        n = neighbour(i, right)
        return n if n and _is_text(all_[n.index]) else None

    def before(i: int) -> Optional[int]:
        """The text on the left, unless it belongs to a button before it."""
        left = near(i, False)
        if not left:
            return None
        b = neighbour(left.index, False)
        return None if b and is_button(all_[b.index]) and not all_[b.index].name and b.gap <= _BESIDE else left.index

    for i in wanting:
        found: Optional[int] = None
        if is_button(all_[i]):
            after, left = near(i, True), near(i, False)
            if after and after.gap <= _BESIDE:
                # Right between two texts nobody can tell.
                if left is None or left.gap > _BESIDE or before(i) is None:
                    found = after.index
            elif after is None:
                found = before(i)
        else:
            found = before(i)
        if found is not None:
            out[i] = replace(all_[i], label=_text(all_[found]))
    return out
