"""How an element is found, and the words for what was looked for. The rules are those of ``Search.swift`` in ViyTest."""
from __future__ import annotations

from dataclasses import dataclass, fields
from typing import Callable, List, NamedTuple, Optional, Pattern, Sequence, Tuple, Union

from ._text import TextMatch, same
from ._tree import Tree
from ._types import ElementInfo, Value, value_fits, value_told

__tracebackhide__ = True

_NOUNS = {
    "Button": ("button", "buttons"), "Window": ("window", "windows"), "Sheet": ("window", "windows"), "TextField": ("field", "fields"), "SecureTextField": ("field", "fields"),
    "TextArea": ("text area", "text areas"), "CheckBox": ("check box", "check boxes"), "RadioButton": ("radio button", "radio buttons"),
    "PopUpButton": ("pop-up button", "pop-up buttons"), "MenuItem": ("menu item", "menu items"), "StaticText": ("text", "texts"), "Row": ("row", "rows"),
    "Group": ("group", "groups"), "Link": ("link", "links"),
}
#: Roles that are met often, to catch a slip of the pen. Others are taken as they are.
ROLES = {*_NOUNS, "ComboBox", "Image", "Slider", "Menu", "MenuButton", "Toolbar", "TabGroup", "Table", "Outline", "List", "Cell", "ScrollArea", "WebArea", "MenuBar", "DisclosureTriangle"}


def check_role(role: Optional[str]) -> Optional[str]:
    if role is None or role in ROLES:
        return role
    bare = role[2:] if role.startswith("AX") else role
    known = next((r for r in ROLES if r.lower() == bare.replace("_", "").replace(" ", "").lower()), bare)
    if known != role:
        raise ValueError(f'The role is written "{known}", not "{role}".')
    return role


def _first_up(s: str) -> str:
    return s[:1].upper() + s[1:]


@dataclass(frozen=True)
class Criteria:
    """What an element has to be like. What is None does not matter."""

    role: Optional[str] = None
    subrole: Optional[str] = None
    id: Optional[str] = None
    name: Optional[TextMatch] = None
    value: Optional[Value] = None
    #: A text in it or in something inside it.
    holds: Optional[TextMatch] = None
    condition: Optional[Callable[[ElementInfo], bool]] = None
    #: Which of several, counted from 0.
    index: Optional[int] = None

    def has_role(self, e: ElementInfo) -> bool:
        if self.role is None:
            return True
        # Save panels and dialogs come as sheets or as windows, whatever the application and the version of macOS like.
        if self.role == "Window":
            return e.is_window
        # A password field is a text field with a subrole.
        return self.role in (e.role, e.subrole)

    def fits(self, e: ElementInfo, by_label: bool = False) -> bool:
        """``by_label``: the text that belongs to a control without a name takes the place of the name."""
        if not self.has_role(e) or (self.subrole is not None and e.subrole != self.subrole) or (self.id is not None and not same(e.identifier, self.id)):
            return False
        if self.value is not None and not value_fits(self.value, e.value):
            return False
        if self.name is not None:
            # The text of a label is its value.
            if not (self.name.fits(e.label) if by_label else self.name.fits(e.name) or (e.role == "StaticText" and self.name.fits(e.text))):
                return False
        return self.condition is None or bool(self.condition(e))

    @property
    def words(self) -> str:
        """``with id "x"``, ``"Save"`` and so on."""
        out = []
        if self.id is not None:
            out.append(f'with id "{self.id}"')
        if self.name is not None:
            out.append(f"matching /{self.name.text.pattern}/" if isinstance(self.name.text, Pattern) else f'with "{self.name.text}" in its name' if self.name.part else f'"{self.name.text}"')
        if self.holds is not None:
            t = self.holds.text
            out.append(f"with a text matching /{t.pattern}/" if isinstance(t, Pattern) else f'with "{t}" in its text' if self.holds.part else f'with the text "{t}"')
        if self.subrole is not None:
            out.append(f"of the subrole {self.subrole}")
        if self.value is not None:
            out.append(f"with the value {value_told(self.value)}")
        if self.condition is not None:
            out.append("that meets the condition of the test")
        if self.index is not None:
            out.append(f"[{self.index}]")
        return " ".join(out)

    @property
    def noun(self) -> Tuple[str, str]:
        """One, and several."""
        return ("element", "elements") if self.role is None else _NOUNS.get(self.role, (f"element {self.role}", f"elements {self.role}"))

    @property
    def nouns(self) -> str:
        return _first_up(self.noun[1])

    def told(self, inside: bool = False) -> str:
        """The thing with all that is known of it: ``Button "Save"``, or ``button "Save"`` with ``inside`` a sentence."""
        return " ".join(w for w in (self.noun[0] if inside else _first_up(self.noun[0]), self.words) if w)


#: Both libraries have to know the same marks; the tests compare this with ViyTest.
MARKS = [f.name for f in fields(Criteria)]


class One(NamedTuple):
    index: int


class Nothing(NamedTuple):
    #: The step that nothing fits, and what it was looked for in.
    step: int
    inside: Optional[int]


class Several(NamedTuple):
    step: int
    all: List[int]


def search(tree: Tree, steps: Sequence[Criteria], start: Optional[int] = None) -> Union[One, Nothing, Several]:
    place, all_ = start, tree.elements
    for n, c in enumerate(steps):
        found = [i for i in tree.inside(place) if c.fits(all_[i])]
        if not found and c.name is not None:
            found = [i for i in tree.inside(place) if c.fits(all_[i], by_label=True)]
        if c.holds is not None:
            t = c.holds
            found = [i for i in found if any(t.fits(all_[k].name) or t.fits(all_[k].text) for k in (i, *tree.inside(i)))]
            # A window holds what its sheet holds; the sheet is the one that is meant, and so with a row in a row.
            found = [i for i in found if not any(k != i and k in tree.inside(i) for k in found)]
        if c.index is not None:
            found = found[c.index:c.index + 1]
        if not found:
            return Nothing(n, place)
        if len(found) > 1:
            return Several(n, found)
        place = found[0]
    return Nothing(0, None) if place is None else One(place)
