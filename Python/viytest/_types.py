"""What ViyVM tells about elements, windows, applications and the network."""
from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import datetime
from typing import Any, Mapping, NamedTuple, Optional, Tuple, Union

from ._text import same

__tracebackhide__ = True

Json = Mapping[str, Any]
#: Value of an element: a text, a number, or true and false, which are 1 and 0.
Value = Union[str, int, float, bool]


class OSVersion(NamedTuple):
    """Version of macOS, compared like ``sys.version_info``: ``vm.os >= (27,)``, ``vm.os.major == 13``."""

    major: int
    minor: int = 0
    patch: int = 0

    @classmethod
    def parse(cls, text: Optional[str]) -> Optional["OSVersion"]:
        """From texts such as ``13.6`` and ``27.3.1``."""
        return cls(*map(int, text.split("."))) if text and re.fullmatch(r"\d+(\.\d+){0,2}", text) else None

    def __str__(self) -> str:
        return f"{self.major}.{self.minor}" + (f".{self.patch}" if self.patch else "")


@dataclass(frozen=True)
class Rect:
    """Pixels of the full screen from the top left."""

    x: float
    y: float
    width: float
    height: float

    @classmethod
    def decode(cls, d: Optional[Json]) -> Optional["Rect"]:
        return None if d is None else cls(d["x"], d["y"], d["width"], d["height"])

    @property
    def max_x(self) -> float:
        return self.x + self.width

    @property
    def max_y(self) -> float:
        return self.y + self.height

    @property
    def json(self) -> Json:
        return {"x": self.x, "y": self.y, "width": self.width, "height": self.height}

    @property
    def line(self) -> str:
        return f"{int(self.x)},{int(self.y)} {int(self.width)}×{int(self.height)}"

    def contains(self, x: float, y: float) -> bool:
        return self.x <= x < self.max_x and self.y <= y < self.max_y

    def is_about(self, other: "Rect") -> bool:
        return all(abs(a - b) <= 2 for a, b in ((self.x, other.x), (self.y, other.y), (self.width, other.width), (self.height, other.height)))


@dataclass(frozen=True)
class AppInfo:
    pid: int
    name: str
    bundle_id: Optional[str] = None

    @classmethod
    def decode(cls, d: Json) -> "AppInfo":
        return cls(d["pid"], d["name"], d.get("bundleID"))


@dataclass(frozen=True)
class WindowInfo:
    id: str
    app: AppInfo
    title: Optional[str]
    identifier: Optional[str]
    frame: Rect
    #: 0 is a normal window; panels, menus and the Dock are higher.
    layer: int
    focused: Optional[bool]
    visible: Optional[Rect]
    share: Optional[float]
    overlay: Optional[bool]
    on_screen: Optional[bool]

    @classmethod
    def decode(cls, d: Json) -> "WindowInfo":
        frame = Rect.decode(d["frame"])
        assert frame is not None
        return cls(d["id"], AppInfo.decode(d["app"]), d.get("title"), d.get("identifier"), frame, d["layer"], d.get("focused"), Rect.decode(d.get("visible")), d.get("share"), d.get("overlay"), d.get("onScreen"))

    @property
    def line(self) -> str:
        out = f"{self.id}  {self.app.name}  {self.frame.line}"
        if self.layer < -1_000_000:
            out += "  on the desktop"
        elif self.layer:
            out += f"  layer {self.layer}"
        if self.title is not None:
            out += f'  "{self.title[:80]}"'
        if self.identifier is not None:
            out += f"  #{self.identifier[:80]}"
        if self.focused:
            out += "  focused"
        if self.overlay:
            out += "  clear, over the whole screen"
        elif self.on_screen is False:
            out += "  not on the screen"
        elif self.share is not None and self.share < 1:
            out += "  covered" if self.share == 0 else f"  visible {max(1, int(self.share * 100))} %" + (f" at {self.visible.line}" if self.visible else "")
        return out


def number(v: Any) -> Optional[float]:
    return float(v) if isinstance(v, (bool, int, float)) else None


def value_fits(wanted: Value, v: Any) -> bool:
    if v is None:
        return wanted == "" and isinstance(wanted, str)
    if isinstance(wanted, str):
        return isinstance(v, str) and same(wanted, v)
    return number(v) == number(wanted)


def value_told(v: Any) -> str:
    n = number(v)
    if isinstance(v, str):
        return f'"{v}"'
    return "?" if n is None else f"{int(n) if n == int(n) else n}"


def _plain(v: Any) -> str:
    return ("true" if v else "false") if isinstance(v, bool) else f"{v}"


def _short(s: str, limit: int) -> str:
    one = s.replace("\n", "⏎")
    return one[:limit] + "…" if len(one) > limit else one


@dataclass(frozen=True)
class ElementInfo:
    """An element as it was at one moment."""

    ref: str
    depth: int
    #: Role and subrole as Accessibility gives them, without "AX".
    role: str
    subrole: Optional[str] = None
    name: Optional[str] = None
    #: The ``accessibilityIdentifier``.
    identifier: Optional[str] = None
    #: For a control without a name: the text that belongs to it.
    label: Optional[str] = None
    #: Never there for password fields.
    value: Optional[Value] = None
    states: Tuple[str, ...] = ()
    actions: Tuple[str, ...] = ()
    frame: Optional[Rect] = None

    @classmethod
    def decode(cls, d: Json) -> "ElementInfo":
        value = d.get("value")
        if isinstance(value, float) and value.is_integer():
            value = int(value)
        return cls(d["ref"], d["depth"], d["role"], d.get("subrole"), d.get("name"), d.get("identifier"), d.get("label"), value, tuple(d.get("states", ())), tuple(d.get("actions", ())), Rect.decode(d.get("frame")))

    @property
    def text(self) -> Optional[str]:
        """The value, if it is a text."""
        return self.value if isinstance(self.value, str) else None

    @property
    def is_on(self) -> Optional[bool]:
        """Of a check box, a radio button or a switch."""
        return None if self.value is None else value_fits(1, self.value)

    @property
    def is_enabled(self) -> bool:
        return "disabled" not in self.states

    @property
    def is_focused(self) -> bool:
        return "focused" in self.states

    @property
    def is_selected(self) -> bool:
        return "selected" in self.states

    @property
    def is_window(self) -> bool:
        return self.role in ("Window", "Sheet", "Drawer")

    @property
    def is_switch(self) -> bool:
        """A switch of AppKit is a ``Button`` in macOS 13, and only its value tells it from others."""
        return self.role == "Button" and self.value is not None and not isinstance(self.value, str)

    @property
    def brief(self) -> str:
        """Short, for lists in messages."""
        out = [f'"{_short(self.name, 60)}"'] if self.name is not None else []
        if self.identifier is not None:
            out.append(f"#{_short(self.identifier, 60)}")
        if self.label is not None:
            out.append(f'label "{_short(self.label, 60)}"')
        if self.value is not None:
            out.append("= " + (f'"{_short(self.value, 60)}"' if isinstance(self.value, str) else value_told(self.value)))
        if not out:
            out.append("without a name")
        if self.states:
            out.append(f"[{' '.join(self.states)}]")
        return " ".join(out)

    @property
    def line(self) -> str:
        """One line of the report of a failed test."""
        out = f"{self.ref}\t{'  ' * self.depth}{self.role}"
        if self.name is not None:
            out += f' "{_short(self.name, 80)}"'
        if self.identifier is not None:
            out += f" #{_short(self.identifier, 80)}"
        if self.label is not None:
            out += f' label "{_short(self.label, 80)}"'
        if isinstance(self.value, str):
            out += f' = "{_short(self.value, 80)}"'
        elif self.value is not None:
            out += f" = {_plain(self.value)}"
        if self.states:
            out += f" [{' '.join(self.states)}]"
        if self.actions:
            out += f" ({' '.join(self.actions)})"
        if self.frame:
            f = self.frame
            out += f" {f.x:.0f},{f.y:.0f} {f.width:.0f}×{f.height:.0f}"
        return out


@dataclass(frozen=True)
class Ran:
    """What a command in the VM left. ``status`` is the exit code, or 128 and the number of the signal."""

    status: int
    output: str
    errors: str
    timed_out: bool = False
    #: Longer output than what is here was cut.
    truncated: bool = False
    #: The question of macOS that the command waited for, in the words on the screen of the VM; the command was ended because of it.
    asked: Optional[str] = None
    #: What to do then, or what else may have been in the way of the command.
    hint: Optional[str] = None

    @classmethod
    def decode(cls, d: Json) -> "Ran":
        return cls(d["status"], d["output"], d["errors"], d.get("timedOut", False), d.get("truncated", False), d.get("asked"), d.get("hint"))


def _clock(date: str) -> str:
    """``12:30:05.123`` of an ISO date."""
    return date[11:].rstrip("Z")


def _date(date: str) -> datetime:
    return datetime.fromisoformat(date.replace("Z", "+00:00"))


def _rounded(x: float) -> int:
    """Half goes up, as in Swift; Python takes the even one."""
    return int(x + 0.5)


@dataclass(frozen=True)
class NetworkConnection:
    """One connection of the VM, or a conversation over UDP."""

    id: int
    proto: str
    #: Name of the server when it is known.
    host: Optional[str]
    address: str
    port: int
    app: Optional[AppInfo]
    began: datetime
    seconds: float
    #: Milliseconds until the server answered.
    connect: Optional[float]
    #: ``connecting``, ``open``, ``closed``, ``refused``, ``reset``, ``no_answer`` or ``blocked``.
    state: str
    #: Bytes of content.
    sent: int
    received: int

    @classmethod
    def decode(cls, d: Json) -> "NetworkConnection":
        return cls(d["id"], d["proto"], d.get("host"), d["address"], d["port"], AppInfo.decode(d["app"]) if d.get("app") else None, _date(d["began"]), d["seconds"], d.get("connect"), d["state"], d["sent"], d["received"])


@dataclass(frozen=True)
class NetworkLookup:
    """One question to DNS. ``result`` is ``ok``, ``not_found``, ``refused``, ``failed``, ``no_answer`` or ``waiting``."""

    id: int
    name: str
    type: str
    began: datetime
    #: Milliseconds until the answer.
    took: Optional[float]
    result: str
    answers: Tuple[str, ...]
    #: A rule answered or stopped it, not the server.
    by_rule: bool

    @classmethod
    def decode(cls, d: Json) -> "NetworkLookup":
        return cls(d["id"], d["name"], d["type"], _date(d["began"]), d.get("took"), d["result"], tuple(d["answers"]), d["byRule"])


# Lines of the report. They are made of the answers as they came: what the runner adds later does no harm here.


def connection_line(d: Json) -> str:
    server = f"{d['host']} ({d['address']})" if d.get("host") is not None else d["address"]
    out = f"{_clock(d['began'])}  c{d['id']}  {d['proto']} {server} port {d['port']}  {d['state']}  {d['seconds']:.1f} s"
    if d.get("connect") is not None:
        out += f"  answered in {_rounded(d['connect'])} ms"
    return out + f"  sent {d['sent']} received {d['received']}  {d['app']['name'] if d.get('app') else 'application unknown'}"


def lookup_line(d: Json) -> str:
    # The names on the way to an address say little.
    numbers = [a for a in d["answers"] if ":" in a or all(c.isnumeric() or c == "." for c in a)]
    answers = " ".join(numbers or d["answers"])
    took = d.get("took")
    return (f"{_clock(d['began'])}  d{d['id']}  dns {d['type']} {d['name']}  {d['result']}" + (f"  {answers}" if d["answers"] else "") + ("" if took is None else f"  {_rounded(took)} ms")
            + ("  by a rule" if d["byRule"] else ""))


def event_line(d: Json) -> str:
    out = f"{_clock(d['ts'])}  {d['type']}"
    w, a, f = d.get("window"), d.get("app"), Rect.decode(d.get("from"))
    if w is not None:
        out += f"  {w['id']} {w['app']['name']} {Rect(**{k: w['frame'][k] for k in ('x', 'y', 'width', 'height')}).line}"
        if w.get("title") is not None:
            out += f'  "{w["title"][:80]}"'
    elif a is not None:
        out += f"  {a['name']}"
    if f:
        out += f"  from {f.line}"
    if d.get("confirmed") is False:
        out += "  unconfirmed"
    if d.get("details") is not None:
        out += f"  {d['details']}"
    return out + f"  [{d['source']}]"
