"""What software changes in the system: files, services, extensions, permissions."""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import TYPE_CHECKING, Any, Dict, List, Mapping, Optional, Sequence, Tuple

from ._errors import VMTestError, seconds

if TYPE_CHECKING:
    from ._vm import VM

__tracebackhide__ = True

#: Parts of the system that are compared, in the order in which they are told.
AREAS = ("files", "daemons", "agents", "background_items", "system_extensions", "kernel_extensions", "network_extensions", "packages", "permissions", "users", "groups", "certificates", "trust", "profiles",
         "rights", "network", "firewall", "ports", "protection")
#: Seconds to wait for the answer about a few hundred thousand files on a slow disk.
_PATIENCE = 210.0
_SIGNS = {"added": "+", "removed": "-", "changed": "~"}


def _area(name: str) -> str:
    if name not in AREAS:
        raise ValueError(f"There is no area {name!r}. There are: {', '.join(AREAS)}.")
    return name


@dataclass(frozen=True)
class SystemMark:
    """How the system was at one moment. It stays in the machine, also when that restarts."""

    name: str
    #: What could not be read then, with the reason: nothing can be said about it later.
    unknown: Mapping[str, str] = field(default_factory=dict)


@dataclass(frozen=True)
class SystemChange:
    """One thing that is different."""

    #: ``"added"``, ``"removed"`` or ``"changed"``.
    kind: str
    area: str
    #: Path, label, identifier or name.
    id: str
    #: How it is now, or how it was when it is gone. When it changed, only what is different.
    facts: Mapping[str, str] = field(default_factory=dict)
    #: How that was before.
    before: Optional[Mapping[str, str]] = None

    @classmethod
    def decode(cls, d: Mapping[str, Any]) -> "SystemChange":
        return cls(d["kind"], d["area"], d["id"], d.get("facts", {}), d.get("before"))

    @property
    def line(self) -> str:
        """As ``viy system changes`` tells it."""
        out, f = f"{_SIGNS[self.kind]} {self.id}", dict(self.facts)
        if self.kind == "changed":
            was = self.before or {}
            parts = [f"{k} {was.get(k, 'none')} → {f.get(k, 'none')}" for k in sorted({*f, *was})]
            return f"{out}: {', '.join(parts)}" if parts else out
        if self.area == "files":
            # Size, owner and mode of a new file are a detail; what is special about it is not.
            type_ = f.get("type")
            special = [*([type_] if type_ and type_ not in ("file", "link") else []), *([f"link to {f['to']}"] if "to" in f else []), *([_size(int(f["size"]))] if type_ == "file" and "size" in f else [])]
            return f"{out} ({', '.join(special)})" if special else out
        name = f.pop("name", self.id)
        if name != self.id:
            out += f' "{name}"'
        return f"{out}: {', '.join(f'{k} {v}' for k, v in sorted(f.items()))}" if f else out


def _size(n: int) -> str:
    if n < 1000:
        return f"{n} bytes"
    v, unit = n / 1000, "KB"
    for u in ("MB", "GB"):
        if v >= 999.5:
            v, unit = v / 1000, u
    return f"{v:.{1 if v < 10 else 0}f} {unit}"


@dataclass(frozen=True)
class SystemChanges:
    """Everything that is different from a mark, each file by itself. ``changes["daemons"]`` gives those of one area."""

    changes: Tuple[SystemChange, ...]
    #: Areas that nobody can tell about, with the reason.
    unknown: Mapping[str, str]
    #: What one has to know to read it right, such as a restart since the mark.
    remarks: Tuple[str, ...]

    def __getitem__(self, area: str) -> List[SystemChange]:
        _area(area)
        return [c for c in self.changes if c.area == area]

    def __str__(self) -> str:
        return "\n".join(f"{c.area}: {c.line}" for c in self.changes) or "nothing changed"


@dataclass(frozen=True)
class SystemExpectation:
    """A change that a test wants to see, or does not mind.

    ``id`` is a path, a label, an identifier or a name, as the change has it; ``*`` stands for anything. A folder means everything in it too.
    """

    #: None: whatever happened to it.
    kind: Optional[str]
    area: str
    id: str

    def __post_init__(self) -> None:
        _area(self.area)

    @classmethod
    def added(cls, area: str, id: str) -> "SystemExpectation":
        return cls("added", area, id)

    @classmethod
    def removed(cls, area: str, id: str) -> "SystemExpectation":
        return cls("removed", area, id)

    @classmethod
    def changed(cls, area: str, id: str) -> "SystemExpectation":
        return cls("changed", area, id)

    @classmethod
    def any(cls, area: str, id: str) -> "SystemExpectation":
        """Whatever happened to it. ``*`` for a whole area."""
        return cls(None, area, id)

    @property
    def json(self) -> Mapping[str, str]:
        return {"area": self.area, "id": self.id, **({} if self.kind is None else {"kind": self.kind})}


def read(vm: "VM", mark: SystemMark) -> Any:
    """As the runner tells it. A long answer comes in parts."""
    whole = vm._call("vm.system_changes", {"mark": mark.name, "all": True}, _PATIENCE)
    after = whole.pop("next", None)
    while after:
        more = vm._call("vm.system_changes", {"next": after}, _PATIENCE)
        whole["changes"] += more["changes"]
        after = more.get("next")
    return whole


def changes(d: Any) -> SystemChanges:
    return SystemChanges(tuple(map(SystemChange.decode, d["changes"])), _unknown(d), tuple(d.get("remarks", ())))


def _unknown(d: Any) -> Mapping[str, str]:
    out: Dict[str, str] = {}
    for u in d["unknown"]:
        out[u["area"]] = f"{out[u['area']]}; {u['why']}" if u["area"] in out else u["why"]
    return out


def mark(vm: "VM", name: str) -> SystemMark:
    a = vm._call("vm.system_mark", {"name": name}, _PATIENCE)
    return SystemMark(a["mark"]["name"], _unknown(a))


def settle(vm: "VM", since: SystemMark, title: str, wanted: Sequence[SystemExpectation], allowed: Optional[Sequence[SystemExpectation]], unknown: Sequence[str], within: float) -> None:
    """Installers and removals leave some of their work to macOS, which is ready a little later."""
    if not isinstance(since, SystemMark):
        raise TypeError(f"since is what vm.mark_system() gave, not {since!r}.")
    for e in (*wanted, *(allowed or ())):
        if not isinstance(e, SystemExpectation):
            raise TypeError(f'This is a viytest.SystemExpectation, such as SystemExpectation.added("files", "/Applications/My.app"), not {e!r}.')
    tolerated = [_area(a) for a in unknown]
    wrong: List[str] = []

    def look() -> Optional[bool]:
        nonlocal wrong
        there = read(vm, since)
        wrong = vm._ask("systemProblems", changes=there, wanted=[e.json for e in wanted], unknown=tolerated, **({} if allowed is None else {"allowed": [e.json for e in allowed]}))
        if not wrong:
            return True
        wrong += [f"Note: {r}" for r in there.get("remarks", ())]
        return None

    if not vm._poll(within, look):
        raise VMTestError(f"{title} after {seconds(within)}.\n" + "\n".join(wrong))
