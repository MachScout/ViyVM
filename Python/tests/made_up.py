"""A machine made of answers, with the same behavior as ``FakeRunner`` in the tests of ViyTest."""
from __future__ import annotations

import copy
from typing import Any, Callable, Dict, List, Mapping, Optional, Tuple

from viytest import VM, OSVersion, ViyError
from viytest._connection import Answer

TEXT_EDIT = {"pid": 5, "name": "TextEdit", "bundleID": "com.apple.TextEdit"}


def rect(x: float, y: float, width: float, height: float) -> Dict[str, float]:
    return {"x": x, "y": y, "width": width, "height": height}


HERE = rect(10, 10, 20, 20)
WHOLE = rect(0, 30, 400, 300)


def el(depth: int, role: str, name: Optional[str] = None, *, id: Optional[str] = None, value: Any = None, states: Any = (), actions: Any = (), at: Optional[Mapping[str, float]] = HERE, ref: str = "", **more: Any) -> Dict[str, Any]:
    out = {"ref": ref or f"r-{role}-{name or id or ''}", "depth": depth, "role": role, "name": name, "identifier": id, "value": value, "states": list(states), "actions": list(actions), "frame": at, **more}
    return {k: v for k, v in out.items() if v is not None}


def win(id: str, app: str, frame: Mapping[str, float] = WHOLE, title: str = "T", layer: int = 0, **more: Any) -> Dict[str, Any]:
    return {"id": id, "app": {"pid": 5, "name": app}, "title": title, "frame": frame, "layer": layer, **more}


def look(*elements: Any, app: Any = TEXT_EDIT, **more: Any) -> Dict[str, Any]:
    return {"elements": list(elements), **({"app": app} if app else {}), **more}


NOTES = [el(0, "Window", "Notes – 3 changes", id="main"), el(1, "TextField", "E-mail", id="email", value="anna@example.com"), el(1, "Button", "Save"), el(1, "Button", "Save as"), el(1, "CheckBox", "Remember", value=1),
         el(1, "Row", ref="r1"), el(2, "StaticText", value="rule 12"), el(1, "Row", ref="r2"), el(2, "StaticText", value="rule 7")]


class MadeUpRunner:
    def __init__(self, *looks: Any) -> None:
        #: Each look takes the next one; the last one stays.
        self.looks: List[Dict[str, Any]] = [copy.deepcopy(l) if isinstance(l, dict) else copy.deepcopy(look(*l)) for l in looks] or [look()]
        self.calls: List[Tuple[str, Any]] = []
        self.windows: List[Any] = []
        self.apps: List[Any] = [TEXT_EDIT]
        self.front: Any = TEXT_EDIT
        self.on_type: Optional[Callable[[str], Optional[str]]] = None
        #: Takes a call before everything else; None leaves it to the usual answers.
        self.answer: Callable[[str, Any], Any] = lambda method, params: None
        self.state: Dict[str, Any] = {}

    def call(self, method: str, params: Optional[Mapping[str, Any]] = None, timeout: float = 30) -> Answer:
        params = dict(params or {})
        self.calls.append((method, params))
        own = self.answer(method, params)
        if own is not None:
            return own if isinstance(own, Answer) else Answer(own)
        if method == "vm.elements":
            now = self.looks.pop(0) if len(self.looks) > 1 and "ref" not in params else self.looks[0]
            return Answer(copy.deepcopy(now) if "ref" not in params else self._part(now, params["ref"]))
        if method == "vm.state":
            return Answer({"name": "vm", "state": "guest_ready", "display": rect(0, 0, 1000, 800), "windows": self.windows, "apps": self.apps, "activeApp": self.front, "personInControl": False,
                           "guest": {"session": {"os": "13.6"}, "root": {"os": "13.6"}}, "unavailable": {}, **self.state})
        if method in ("vm.events", "vm.net_log"):
            return Answer({"events": [], "connections": [], "lookups": [], "cursor": "r-7", "remaining": 0})
        if method in ("vm.exec", "vm.exec_root"):
            return Answer({"status": 0, "output": "", "errors": ""})
        if method == "vm.conditions_set":
            return Answer({"steps": [], "state": {}})
        if method == "vm.screenshot":
            return Answer({"stream": 1}, b"PNG")
        if method == "vm.input":
            for a in params["actions"]:
                if a["action"] == "type":
                    came = self.on_type(a["text"]) if self.on_type else a["text"]
                    for e in self.looks[0]["elements"]:
                        if "focused" in e.get("states", ()):
                            e.pop("value", None)
                            e.update({} if came is None else {"value": came})
        return Answer({})

    def _part(self, now: Any, ref: str) -> Any:
        all_ = now["elements"]
        i = next((n for n, e in enumerate(all_) if e["ref"] == ref), None)
        if i is None:
            raise ViyError("stale_ref", "gone")
        end = next((n for n in range(i + 1, len(all_)) if all_[n]["depth"] <= all_[i]["depth"]), len(all_))
        return {"elements": [{**e, "depth": e["depth"] - all_[i]["depth"]} for e in copy.deepcopy(all_[i:end])]}

    def of(self, method: str) -> List[Any]:
        return [p for m, p in self.calls if m == method]

    @property
    def inputs(self) -> List[Any]:
        return [a for p in self.of("vm.input") for a in p["actions"]]

    def vm(self, os: Tuple[int, ...] = (13, 6), **more: Any) -> VM:
        return VM("test-x", "img", OSVersion(*os), self, interval=0.005, grace=0.02, **more)
