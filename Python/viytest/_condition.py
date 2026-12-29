"""Something of the whole machine to wait for."""
from __future__ import annotations

from dataclasses import dataclass, replace
from typing import Any, Dict, Optional

from ._types import Rect

__tracebackhide__ = True

EVENTS = (
    "app.launched", "app.terminated", "app.activated", "window.opened", "window.closed", "window.moved", "window.resized", "window.hidden", "window.shown", "window.focused",
    "window.title_changed", "sheet.opened", "menu.opened", "menu.closed", "session.locked", "session.unlocked", "guest.connected", "guest.disconnected", "events.gap",
    "control.taken", "control.released", "recording.started", "recording.stopped", "network.changed",
    "macos.update", "app.crashed",
)


@dataclass(frozen=True)
class Condition:
    """For ``vm.expect(…)`` and ``vm.never(…)``. Texts match when they contain the given one, whatever the case."""

    wait: Dict[str, Any]
    words: str

    @staticmethod
    def _make(words: str, kind: str, **fields: Any) -> "Condition":
        return Condition({"kind": kind, **{k: v for k, v in fields.items() if v is not None}}, words)

    @staticmethod
    def window(titled: Optional[str] = None, *, of: Optional[str] = None, id: Optional[str] = None) -> "Condition":
        """A window, of an application by its name or bundle identifier."""
        return Condition._make("a window" + _of(of, titled) + ("" if id is None else f' with id "{id}"'), "window", app=of, title=titled, id=id)

    @staticmethod
    def app(called: str) -> "Condition":
        """An application that runs."""
        return Condition._make(f"{called} running", "app", app=called)

    @staticmethod
    def event(type: str, *, of: Optional[str] = None, titled: Optional[str] = None) -> "Condition":
        """It happened since the last action of the test: ``"window.opened"``, ``"app.crashed"``."""
        if type not in EVENTS:
            raise ValueError(f"There is no event {type!r}. There are: {', '.join(EVENTS)}.")
        return Condition._make(f"the event {type}" + _of(of, titled), "event", app=of, title=titled, event=type)

    @staticmethod
    def connection(to: str) -> "Condition":
        """A connection to the server, or something sent to it, since the last action: a name, ``*.name`` or an address. Needs ``network=True``."""
        return Condition._make(f"a connection to {to}", "connection", host=to)

    @staticmethod
    def lookup(name: str) -> "Condition":
        """A question to DNS since the last action. Needs ``network=True``."""
        return Condition._make(f"a DNS lookup of {name}", "lookup", host=name)

    @staticmethod
    def text(text: str, *, region: Optional[Rect] = None) -> "Condition":
        """A text on the screen, read by text recognition: for what Accessibility does not show."""
        return Condition._make(f'the text "{text}" on the screen', "text", text=text, region=None if region is None else region.json)

    @property
    def gone(self) -> "Condition":
        """The opposite, for windows, applications and texts: ``Condition.window("Save").gone``."""
        wait = {k: v for k, v in self.wait.items() if k != "gone"}
        return replace(self, wait=wait if self.wait.get("gone") else {**wait, "gone": True}, words=f"gone: {self.words}")


def _of(app: Optional[str], title: Optional[str]) -> str:
    return ("" if app is None else f" of {app}") + ("" if title is None else f' "{title}"')
