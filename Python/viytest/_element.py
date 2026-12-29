"""Applications, windows and elements: where to look, what to do there and what to wait for."""
from __future__ import annotations

from dataclasses import dataclass, replace
from pathlib import PurePosixPath
from typing import TYPE_CHECKING, Any, Callable, Dict, List, NamedTuple, NoReturn, Optional, Pattern, Sequence, Tuple, Union

from ._errors import ViyError, VMTestError, say, seconds, step
from ._search import Criteria, Nothing, One, Several, check_role, search
from ._text import has, is_called, match, same
from ._tree import Tree, cover, labelled, visible_point
from ._types import ElementInfo, Value, WindowInfo, value_fits, value_told

if TYPE_CHECKING:
    from ._vm import VM

__tracebackhide__ = True

Text = Union[str, Pattern[str]]
#: So many elements are read at once.
_LIMIT = 5000


@dataclass(frozen=True)
class Place:
    """A way to an element, step by step. Nothing is looked for until somebody works with it."""

    vm: "VM"
    #: ``app``, ``menu_bar`` or ``screen``.
    root: str
    app: str = ""
    steps: Tuple[Criteria, ...] = ()

    def adding(self, c: Criteria) -> "Element":
        return Element(replace(self, steps=(*self.steps, c)))


class Container:
    """Where to look for elements: an application, a window, a group, or the whole machine."""

    @property
    def _place(self) -> Place:
        raise NotImplementedError

    def element(self, role: Optional[str] = None, *, id: Optional[str] = None, name: Optional[Text] = None, containing: Optional[str] = None, value: Optional[Value] = None,
                subrole: Optional[str] = None, where: Optional[Callable[[ElementInfo], bool]] = None) -> "Element":
        """An element with all of these marks.

        ``role`` is that of Accessibility without "AX", such as ``"Slider"``. ``id`` is the ``accessibilityIdentifier``. ``name`` is the whole
        name or a regular expression that is searched for in it, ``containing`` a part of the name, whatever the case. ``where`` is any
        other condition: ``where=lambda e: e.is_enabled``.
        """
        return self._place.adding(Criteria(check_role(role), subrole, id, match(name, containing), value, condition=where))

    def window(self, title: Optional[Text] = None, *, id: Optional[str] = None, containing: Optional[str] = None) -> "Element":
        """A window, a dialog or a sheet."""
        return self.element("Window", id=id, name=title, containing=containing)

    def button(self, name: Optional[Text] = None, *, id: Optional[str] = None, containing: Optional[str] = None) -> "Element":
        return self.element("Button", id=id, name=name, containing=containing)

    def check_box(self, name: Optional[Text] = None, *, id: Optional[str] = None, containing: Optional[str] = None) -> "Element":
        return self.element("CheckBox", id=id, name=name, containing=containing)

    def radio_button(self, name: Optional[Text] = None, *, id: Optional[str] = None, containing: Optional[str] = None) -> "Element":
        return self.element("RadioButton", id=id, name=name, containing=containing)

    def pop_up_button(self, name: Optional[Text] = None, *, id: Optional[str] = None, containing: Optional[str] = None) -> "Element":
        return self.element("PopUpButton", id=id, name=name, containing=containing)

    def menu_item(self, name: Optional[Text] = None, *, id: Optional[str] = None, containing: Optional[str] = None) -> "Element":
        return self.element("MenuItem", id=id, name=name, containing=containing)

    def text_field(self, name: Optional[Text] = None, *, id: Optional[str] = None, containing: Optional[str] = None) -> "Element":
        return self.element("TextField", id=id, name=name, containing=containing)

    def text_area(self, name: Optional[Text] = None, *, id: Optional[str] = None, containing: Optional[str] = None) -> "Element":
        return self.element("TextArea", id=id, name=name, containing=containing)

    def link(self, name: Optional[Text] = None, *, id: Optional[str] = None, containing: Optional[str] = None) -> "Element":
        return self.element("Link", id=id, name=name, containing=containing)

    def group(self, name: Optional[Text] = None, *, id: Optional[str] = None) -> "Element":
        return self.element("Group", id=id, name=name)

    def row(self, text: Optional[Text] = None, *, containing: Optional[str] = None) -> "Element":
        """A row of a table or list by a text in it: ``window.row("curl").button("Delete")``. Only rows that can be seen are there."""
        return self._place.adding(Criteria("Row", holds=match(text, containing)))

    def text(self, text: Optional[Text] = None, *, id: Optional[str] = None, containing: Optional[str] = None) -> "Element":
        """A label with this text."""
        return self.element("StaticText", id=id, name=text, containing=containing)


class App(Container):
    """An application of the machine, running or not."""

    def __init__(self, vm: "VM", called: str) -> None:
        self._vm = vm
        #: Its name or bundle identifier.
        self.called = called

    def __repr__(self) -> str:
        return f"App({self.called!r})"

    @property
    def _place(self) -> Place:
        return Place(self._vm, "app", self.called)

    @property
    def menu_bar(self) -> "Element":
        """Its menus, with the items of closed ones too; the application has to be in front. ``app.menu_bar.menu_item("Save…").press()``"""
        return Place(self._vm, "menu_bar", self.called).adding(Criteria("MenuBar"))

    @step
    def expect(self, *, running: Optional[bool] = None, active: Optional[bool] = None, within: float = 10) -> None:
        """Waits until it runs, or with ``running=False`` until it has ended. ``active`` means in front."""
        if (running is None) == (active is None):
            raise TypeError("Say one thing to expect: running= or active=.")

        def look() -> Optional[bool]:
            s = self._vm._state()
            if active is not None:
                return True if (s.active_app is not None and self._is(s.active_app.name, s.active_app.bundle_id)) == active else None
            return None if s.apps is None else True if any(self._is(a.name, a.bundle_id) for a in s.apps) == running else None

        if self._vm._poll(within, look):
            return
        words = ("did not come to the front" if active else "is still in front") if active is not None else "is not running" if running else "is still running"
        try:
            apps = self._vm._state().apps
        except ViyError:
            apps = None
        raise VMTestError(f"{self.called} {words} after {seconds(within)}. Running: {'?' if apps is None else ', '.join(a.name for a in apps)}.")

    @step
    def kill(self) -> None:
        """Ends it at once, without questions about unsaved documents."""
        self._vm._mark()
        pids = [str(a.pid) for a in self._vm._state().apps or () if self._is(a.name, a.bundle_id)]
        if pids:
            self._vm._exec(command=["/bin/kill", "-9", *pids])

    def _is(self, name: str, bundle_id: Optional[str]) -> bool:
        return is_called(name, self.called) or is_called(bundle_id, self.called)


class Found(NamedTuple):
    info: ElementInfo
    #: Outermost first.
    around: Sequence[ElementInfo]
    #: Its menu is open and has to be scrolled to it.
    hidden_in_menu: bool = False


class NotThere(NamedTuple):
    #: The step that nothing fits, and others of its kind.
    step: int
    near: List[ElementInfo]


class Many(NamedTuple):
    step: int
    all: List[ElementInfo]


class Partly(NamedTuple):
    """A part of the elements is missing, so nothing is certain."""

    why: List[str]


class NoApp(NamedTuple):
    pass


Look = Union[Found, NotThere, Many, Partly, NoApp]


class _Expected(NamedTuple):
    words: str
    #: None when it is so, else how it is.
    wrong: Callable[[ElementInfo], Optional[str]]


def _state(name: str, on: bool, words: str) -> _Expected:
    return _Expected(words, lambda e: None if (name in e.states) == on else f"its state is [{' '.join(e.states)}], expected: {words}")


def _expected(value: Any, value_containing: Optional[str], enabled: Optional[bool], focused: Optional[bool], selected: Optional[bool]) -> List[_Expected]:
    out = []
    for name, state, on in (("enabled", "disabled", None if enabled is None else not enabled), ("focused", "focused", focused), ("selected", "selected", selected)):
        if on is not None:
            out.append(_state(state, on, state if on else "enabled" if name == "enabled" else f"not {state}"))

    def now(e: ElementInfo) -> str:
        return f"its value is {'empty' if e.value is None else value_told(e.value)}"

    if isinstance(value, Pattern):
        out.append(_Expected(f"has a value matching /{value.pattern}/", lambda e: None if value.search(e.text or "") else f"{now(e)}, expected to match /{value.pattern}/"))
    elif value is not None:
        out.append(_Expected(f"has the value {value_told(value)}", lambda e: None if value_fits(value, e.value) else f"{now(e)}, expected: {value_told(value)}"))
    if value_containing is not None:
        part = value_containing
        out.append(_Expected(f'has "{part}" in its value', lambda e: None if has(e.text, part) else f'{now(e)}, expected to contain "{part}"'))
    return out


class Element(Container):
    """An element of an interface, a window too. It is looked for anew each time something is done with it, and nothing before that."""

    def __init__(self, place: Place) -> None:
        self.__place = place

    @property
    def _place(self) -> Place:
        return self.__place

    @property
    def _vm(self) -> "VM":
        return self.__place.vm

    @property
    def first(self) -> "Element":
        """The first of several."""
        return self[0]

    def __getitem__(self, index: int) -> "Element":
        """One of several, counted from 0."""
        if not isinstance(index, int) or index < 0:
            raise ValueError("An element is taken by its number, counted from 0.")
        *before, last = self._place.steps
        return Element(replace(self._place, steps=(*before, replace(last, index=index))))

    #: Python would count through it for ever.
    __iter__ = None  # type: ignore[assignment]

    def __bool__(self) -> NoReturn:
        raise TypeError(f"{self}: this is only a way to look for it. Whether it is there tells .expect(exists=True), or .all().")

    def __str__(self) -> str:
        return self._place.steps[-1].told()

    def __repr__(self) -> str:
        return f"<{self}>"

    # Finding

    def _look(self) -> Tuple[Look, Optional[str]]:
        """What is there now, and the name of the application."""
        place = self._place
        for c in place.steps:
            if c.id is not None and c.id.startswith("_NS:"):
                raise VMTestError(f'macOS made up the identifier "{c.id}", and it will be another one in another version. Search by role, name or value, or give the element an accessibilityIdentifier.')
        r = self._vm._elements(**{"app": {"app": place.app}, "menu_bar": {"scope": "menu_bar"}, "screen": {"scope": "screen"}}[place.root], identified=True, limit=_LIMIT, seconds=5)
        if (place.root == "app" and r.app is None) or (place.root == "menu_bar" and not (r.app and (is_called(r.app.name, place.app) or is_called(r.app.bundle_id, place.app)))):
            return NoApp(), None
        name, tree = r.app.name if r.app else None, Tree(r.elements)
        now = self._result(tree, 0, r.lacks, ())
        # A window or a group that is found can be read alone, and then it fits.
        if isinstance(now, Partly):
            for n in range(len(place.steps) - 1, 0, -1):
                at = search(tree, place.steps[:n])
                if isinstance(at, One):
                    part = self._vm._elements(ref=tree.elements[at.index].ref, identified=True, limit=_LIMIT, seconds=5)
                    return self._result(Tree(part.elements), n, part.lacks, tree.around(at.index), 0), name
        return now, name

    def _result(self, tree: Tree, done: int, lacks: List[str], before: Sequence[ElementInfo], start: Optional[int] = None) -> Look:
        if start is not None and not tree.elements:
            return Partly([*lacks, "no_answer"])
        steps = self._place.steps
        r = search(tree, steps[done:], start)
        if isinstance(r, Several):
            return Many(r.step + done, [tree.elements[i] for i in r.all])
        if isinstance(r, One):
            # One of several was asked for by its place, and those before it are all here.
            if lacks and steps[-1].index is None:
                return Partly(lacks)
            return Found(tree.elements[r.index], [*before, *tree.around(r.index)], tree.is_hidden_in_menu(r.index))
        if lacks:
            return Partly(lacks)
        c, here = steps[r.step + done], [tree.elements[i] for i in tree.inside(r.inside)]
        return NotThere(r.step + done, [e for e in here if (e.identifier is not None if c.role is None else c.has_role(e))])

    def _whereabouts(self, number: int, app: Optional[str]) -> str:
        """``inside window with id "main" (in TextEdit)``"""
        place = self._place
        root = {"app": f"in {app or place.app}", "menu_bar": f"in the menus of {app or place.app}", "screen": "on the screen"}[place.root]
        holders = " ← ".join(c.told(inside=True) for c in reversed(place.steps[:number]))
        return f"inside {holders} ({root})" if holders else root

    def _explain(self, look: Look, app: Optional[str], after: Optional[float]) -> str:
        time, steps = "" if after is None else f" after {seconds(after)}", self._place.steps

        def told(all_: Sequence[ElementInfo]) -> str:
            return ", ".join(e.brief for e in all_[:12]) + (f" … {len(all_) - 12} more" if len(all_) > 12 else "")

        if isinstance(look, Found):
            return f"{self} is there: {look.info.brief}."
        if isinstance(look, NotThere):
            c = steps[look.step]
            out = f"No {c.told(inside=True)} {self._whereabouts(look.step, app)}{time}.\n"
            if not look.near:
                return out + ("No elements with identifiers are there." if c.role is None else f"No {c.noun[1]} are there.")
            return out + (f"Identifiers there: {told(look.near)}" if c.role is None else f"{c.nouns} there: {told(look.near)}")
        if isinstance(look, Many):
            return f"{steps[look.step].told()}: {len(look.all)} fit {self._whereabouts(look.step, app)}. Narrow the search, or take .first or [index].\nThey are: {told(look.all)}"
        if isinstance(look, Partly):
            silent = " The application did not answer everything, though the library waited longer." if "no_answer" in look.why else ""
            return f"{self}: the list of elements is incomplete ({', '.join(sorted(set(look.why)))}), so there is no certain answer{time}.{silent} Narrow the search to a window or a group."
        return f"{self._place.app} is not in front, so its menus can't be seen." if self._place.root == "menu_bar" else f"{self._place.app} is not running." if self._place.root == "app" else "There is no application."

    def _find(self, within: float, check: Callable[[Found, Optional[Found]], Optional[str]] = lambda f, before: None) -> Found:
        """Looks until exactly one is there and ``check`` has nothing against it: that says what is wrong, and gets what the last look found."""
        last: Optional[Tuple[Look, Optional[str]]] = None
        before: Optional[Found] = None
        wrong: Optional[str] = None

        def look() -> Optional[Found]:
            nonlocal last, before, wrong
            last = self._look()
            now = last[0]
            if not isinstance(now, Found):
                before = wrong = None
                return None
            wrong = check(now, before)
            before = now
            return None if wrong else now

        found = self._vm._poll(within, look, unsure=lambda: last is not None and isinstance(last[0], Partly))
        if found:
            return found
        if last is None:
            raise VMTestError(f"{self}: no answer in {seconds(within)}.")
        if wrong:
            raise VMTestError(f"{self} {self._whereabouts(len(self._place.steps) - 1, last[1])}: {wrong} (waited {seconds(within)}).")
        raise VMTestError(self._explain(last[0], last[1], within))

    # Reading

    @step
    def info(self, *, within: float = 10) -> ElementInfo:
        """What is known of the element, as soon as it is there."""
        return self._find(within).info

    @step
    def all(self) -> List[ElementInfo]:
        """Everything that fits now, for counting and for lists."""

        def look() -> Optional[List[ElementInfo]]:
            now, app = self._look()
            last = len(self._place.steps) - 1
            if isinstance(now, Found):
                return [now.info]
            if isinstance(now, Many) and now.step == last:
                return now.all
            if isinstance(now, NotThere) and now.step == last:
                return []
            text = self._explain(now, app, None)
            # A busy application answers a moment later.
            raise ViyError("timeout", text) if isinstance(now, Partly) else VMTestError(text)

        return self._vm._poll(5, look) or []

    # Mouse and keyboard

    @step
    def click(self, *, within: float = 10) -> None:
        """Waits until a person could click it, and clicks."""
        self._click("left", 1, within)

    @step
    def double_click(self, *, within: float = 10) -> None:
        self._click("left", 2, within)

    @step
    def right_click(self, *, within: float = 10) -> None:
        self._click("right", 1, within)

    def _click(self, button: str, count: int, within: float) -> None:
        found, (x, y) = self._ready(within, in_menu=True)
        # The click by element scrolls a menu that goes on beyond its edge, and waits until the menu has closed after the choice.
        by_element = found.hidden_in_menu or found.info.role == "MenuItem"
        at: Dict[str, Any] = {"element": {"ref": found.info.ref, "scope": "screen"}} if by_element else {"x": x, "y": y}
        self._vm._input({"action": "click", **at, "button": button, "count": count})

    @step
    def drag(self, to: "Element", *, within: float = 10) -> None:
        """Drags it onto another element."""
        a, b = self._ready(within)[1], to._ready(within)[1]
        self._vm._input({"action": "drag", "x": a[0], "y": a[1], "toX": b[0], "toY": b[1]})

    @step
    def type(self, text: str, *, append: bool = False, within: float = 10) -> None:
        """Clicks the field and types with the keyboard, in place of what is there; with ``append`` after it.

        Only what the keyboard layout that is active in the VM has; for the rest there are ``paste`` and ``set``. When none of the text came, or only its end, it is typed
        once more, and the output of the tests says so.
        """
        field = self._focus(within)
        actions = [{"action": "key", "keys": "cmd+down" if append else "cmd+a"}]
        if text:
            actions.append({"action": "type", "text": text})
        elif not append:
            actions.append({"action": "key", "keys": "delete"})
        self._vm._input(*actions)
        # What is typed after other text, or ends with Return, can't be typed twice.
        if append or not text or any(c in "\n\r\t\v\f\x85\u2028\u2029" for c in text) or "secure" in field.states or not self._is_lost(text, field):
            return
        say(f"{self}: the typed text was lost, because the application did not take keys yet; typing it once more")
        self._vm._input(*actions)

    @step
    def paste(self, text: str, *, append: bool = False, within: float = 10) -> None:
        """Clicks the field and pastes the text with Cmd+V, in place of what is there; with ``append`` after it. Any language, and long texts at once.

        The pasteboard of the VM gets back what it held.
        """
        self._focus(within)
        self._vm._input({"action": "key", "keys": "cmd+down" if append else "cmd+a"}, {"action": "paste", "text": text})

    def _is_lost(self, text: str, field: ElementInfo) -> bool:
        """A field may have the focus a moment before its window takes keys: then nothing comes, or only the end.

        A field that changes what is typed into it, as for phone numbers, has lost nothing.
        """
        before = field.text or ""

        def came() -> Optional[bool]:
            try:
                there = self._vm._elements(ref=field.ref, depth=0, limit=5).elements
            except ViyError as e:
                if e.code != "stale_ref":
                    raise
                return True
            if not there:
                return True
            now = there[0].text or ""
            if same(now, text) or (text in now and text not in before):
                return True
            return None if not now or same(now, before) or text.startswith(now) or text.endswith(now) else True

        return self._vm._poll(2, came) is None

    @step
    def type_credential(self, account: str, field: str, *, submit: bool = False, within: float = 10) -> None:
        """Types a value of the Keychain into the field, without telling it to the test. See ``VM.type_credential``."""
        self._vm._type_credential(account, field, self._focus(within).ref, submit)

    def _focus(self, within: float) -> ElementInfo:
        found, (x, y) = self._ready(within)
        info = found.info
        if info.is_focused:
            return info
        self._vm._input({"action": "click", "x": x, "y": y, "button": "left", "count": 1})

        # By its ref: a search by the value or by a condition may not fit any more.
        def focused() -> Optional[bool]:
            return True if any(e.is_focused for e in self._vm._elements(ref=info.ref, depth=5, limit=50).elements) else None

        if self._vm._poll(1.5, focused):
            return info
        self._try_action(info.ref, "focus")
        if not self._vm._poll(1.5, focused):
            raise VMTestError(f"{self}: the field did not get the focus after a click, so nothing was typed.")
        return info

    def _try_action(self, ref: str, action: str) -> None:
        try:
            self._vm._call("vm.element_action", {"ref": ref, "action": action})
        except ViyError:
            pass

    # Accessibility

    @step
    def press(self, *, within: float = 10) -> None:
        """Presses it through Accessibility: works when something covers it, and tells less about what a person can do."""
        self._act({"action": "press"}, within)

    @step
    def set(self, value: Value, *, within: float = 10) -> None:
        """Sets the value through Accessibility: any language, and also sliders."""
        self._act({"action": "set_value", "value": int(value) if isinstance(value, bool) else value}, within)

    def _act(self, action: Dict[str, Any], within: float) -> None:
        name = action["action"]

        # An element that turned into another one between the look and the action is looked for again.
        def act() -> bool:
            info = self._find(within, lambda f, before: None if f.info.is_enabled else "is still disabled").info
            self._vm._mark()
            try:
                self._vm._call("vm.element_action", {"ref": info.ref, **action})
            except ViyError as e:
                if e.code != "action_unsupported":
                    raise
                raise VMTestError(f"{self} can't do this through Accessibility ({name}). It can: {', '.join(info.actions) or 'nothing'}.", e)
            return True

        if not self._vm._poll(within, act):
            raise VMTestError(f"{self}: the action {name} did not work in {seconds(within)}.")

    # Ready for the mouse

    def _ready(self, within: float, in_menu: bool = False) -> Tuple[Found, Tuple[float, float]]:
        """Waits until a person could click it: it is there, enabled, at rest, and nothing covers it.

        With ``in_menu`` also when its menu has to be scrolled to it first; then the point says nothing.
        """
        scrolled, times, point = "", 0, (0.0, 0.0)

        def check(f: Found, before: Optional[Found]) -> Optional[str]:
            nonlocal scrolled, times, point
            e = f.info
            if not e.is_enabled:
                return "is still disabled"
            if e.frame is None or e.frame.width <= 0 or e.frame.height <= 0:
                return "has no place on the screen"
            # A menu, a window or a sheet that is opening still moves.
            if before is None:
                return "has only just appeared"
            if before.info.ref != e.ref or before.info.frame != e.frame:
                return "is still moving"
            if f.hidden_in_menu:
                return None if in_menu else "lies outside the visible part of its menu"
            state = self._vm._state()
            p = visible_point(e, f.around, state.display)
            if p is None:
                # The guest also finds a way through the scroll areas around it. A long list may need more than one turn, as for a click by element.
                if scrolled != e.ref:
                    scrolled, times = e.ref, 0
                if times < 3 and ("scroll_to_visible" in e.actions or any(a.role == "ScrollArea" for a in f.around)):
                    times += 1
                    self._try_action(e.ref, "scroll_to_visible")
                return "lies outside the visible part"
            point = p
            return _covered(f, p, state.windows or ())

        return self._find(within, check), point

    # Expecting

    @step
    def expect(self, *, exists: Optional[bool] = None, value: Union[None, Value, Pattern[str]] = None, value_containing: Optional[str] = None, enabled: Optional[bool] = None,
               focused: Optional[bool] = None, selected: Optional[bool] = None, within: float = 10) -> Optional[ElementInfo]:
        """Waits until it is so, all of it at the same time; when it does not become so in time, the test ends here.

        ``exists=False`` waits until it is gone. An application that does not answer proves nothing.
        """
        wanted = _expected(value, value_containing, enabled, focused, selected)
        _check_words(exists, wanted)
        if exists is not False:
            return self._find(within, lambda f, before: next((w for w in (x.wrong(f.info) for x in wanted) if w), None)).info
        last: Optional[Tuple[Look, Optional[str]]] = None

        def look() -> Optional[bool]:
            nonlocal last
            last = self._look()
            return True if isinstance(last[0], (NotThere, NoApp)) else None

        if self._vm._poll(within, look, unsure=lambda: last is not None and isinstance(last[0], Partly)):
            return None
        if last is None:
            raise VMTestError(f"{self}: no answer in {seconds(within)}.")
        now, app = last
        if isinstance(now, Found):
            raise VMTestError(f"{self} is still there after {seconds(within)}: {now.info.brief}.")
        if isinstance(now, Many):
            raise VMTestError(f"{self}: {len(now.all)} are still there after {seconds(within)}: {', '.join(e.brief for e in now.all[:5])}.")
        raise VMTestError(self._explain(now, app, within))

    @step
    def never(self, *, during: float, exists: Optional[bool] = None, value: Union[None, Value, Pattern[str]] = None, value_containing: Optional[str] = None, enabled: Optional[bool] = None,
              focused: Optional[bool] = None, selected: Optional[bool] = None) -> None:
        """Watches for ``during`` seconds, and ends the test as soon as it becomes so."""
        wanted = _expected(value, value_containing, enabled, focused, selected)
        _check_words(exists, wanted)
        gone, last, looks = exists is False, len(self._place.steps) - 1, 0
        words = "is gone" if gone else " and ".join(w.words for w in wanted) or "is there"

        def is_so(now: Look) -> Optional[str]:
            """How it is, when it is so."""
            if gone:
                return "it is gone" if isinstance(now, (NotThere, NoApp)) else None
            if isinstance(now, Found):
                return None if any(w.wrong(now.info) for w in wanted) else now.info.brief
            return ", ".join(e.brief for e in now.all[:5]) if isinstance(now, Many) and not wanted and now.step == last else None

        def look() -> Optional[str]:
            nonlocal looks
            now = self._look()[0]
            looks += not isinstance(now, Partly)
            return is_so(now)

        seen = self._vm._poll(during, look)
        if seen:
            raise VMTestError(f"{self}: should not have happened in {seconds(during)}, but did ({words}): {seen}.")

        # A slow guest: one whole look after the time still tells that it is not so. If it is so by then, nobody knows since when.
        def once_more() -> Optional[bool]:
            now = self._look()[0]
            return None if isinstance(now, Partly) else is_so(now) is None and (gone or bool(wanted) or not isinstance(now, Many))

        if not looks and not self._vm._poll(self._vm._grace, once_more):
            raise VMTestError(f"{self}: not all elements could be read in {seconds(during)}, so there is no certain answer.")


def _check_words(exists: Optional[bool], wanted: List[_Expected]) -> None:
    if exists is None and not wanted:
        raise TypeError("Say what is meant: exists=, value=, value_containing=, enabled=, focused= or selected=.")
    if exists is False and wanted:
        raise TypeError("exists=False can't be asked together with something else.")


def _covered(f: Found, at: Tuple[float, float], windows: Sequence[WindowInfo]) -> Optional[str]:
    """What lies over the element at a point; None when nothing does."""
    c = cover(f.info, at, f.around, windows)
    if c is None:
        return None
    if isinstance(c, WindowInfo):
        return f"is covered by a window of {c.app.name}" + (f' "{c.title}"' if c.title else "")
    # The menu bar is not among the windows.
    return "there is no window at this place" if f.info.is_window or any(e.is_window for e in f.around) else None


def app_word(app: str) -> str:
    """What an application is called: the name of the file, when a path is given."""
    return PurePosixPath(app).stem if "/" in app else app
