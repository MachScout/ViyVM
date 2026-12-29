"""What applications find around them: language, time, free space, appearance."""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from typing import TYPE_CHECKING, Any, Dict, List, Mapping, Optional, Sequence, Tuple

from ._errors import ViyError, VMTestError, step

if TYPE_CHECKING:
    from ._vm import VM

__tracebackhide__ = True

#: In the order in which they are told.
NAMES = ("language", "region", "timeZone", "time", "freeSpace", "appearance", "accent", "textCorrections", "moreContrast", "lessMotion", "lessTransparency", "textSize")
APPEARANCES = ("light", "dark", "auto")
ACCENTS = ("multicolor", "graphite", "red", "orange", "yellow", "green", "blue", "purple", "pink")
TEXT_SIZES = ("small", "standard", "large", "huge")
#: Megabytes that macOS and the guest tools need.
LEAST_SPACE = 100

_LANGUAGE = re.compile(r"([A-Za-z]{2,3})(?:[-_]([A-Za-z]{4}))?(?:[-_]([A-Za-z]{2}|[0-9]{3}))?")
_REGION = re.compile(r"[A-Za-z]{2}|[0-9]{3}")

Change = Dict[str, Any]


def _one_of(what: str, word: str, words: Sequence[str]) -> str:
    if word not in words:
        raise ValueError(f"There is no {what} {word!r}. There are: {', '.join(words)}.")
    return word


def _check_language(tag: str) -> "re.Match[str]":
    m = _LANGUAGE.fullmatch(tag)
    if not m:
        raise ValueError(f'"{tag}" is not a language. Write it like uk, pt-BR or zh-Hans.')
    return m


def _check_region(code: str) -> str:
    if not _REGION.fullmatch(code):
        raise ValueError(f'"{code}" is not a region. Write two letters, like UA.')
    return code.upper()


def language_arguments(language: Optional[str], region: Optional[str]) -> List[str]:
    """For the start of one application, which needs nothing else to be changed."""
    out: List[str] = []
    m, place, words = _check_language(language) if language is not None else None, None if region is None else _check_region(region), "en"
    if m:
        own = m[3].upper() if m[3] else None
        words = "-".join([m[1].lower(), *([m[2].capitalize()] if m[2] else [])])
        out += ["-AppleLanguages", '("' + "-".join([words, *([own] if own else [])]) + '")']
        place = place or own
    if place:
        out += ["-AppleLocale", f"{words}_{place}"]
    elif m:
        out += ["-AppleLocale", words]
    return out


@dataclass(frozen=True)
class VMCondition:
    """One thing that applications find around them, for ``viytest.vm(…, conditions=[…])`` and ``vm.conditions``.

    Of two of the same kind the later one counts.
    """

    _change: Tuple[Tuple[str, Any], ...]

    @classmethod
    def language(cls, tag: str, *, everywhere: bool = False) -> "VMCondition":
        """Such as ``uk``, ``pt-BR``. Applications that start from then on have it.

        ``everywhere`` restarts macOS, so that Finder and the menu bar have it too; that takes about a minute. For one application there is
        ``vm.launch(…, language="uk")``, which changes nothing else.
        """
        _check_language(tag)
        return cls((("language", tag), *_RESTART[everywhere]))

    @classmethod
    def region(cls, code: str, *, everywhere: bool = False) -> "VMCondition":
        """For dates and numbers, such as ``UA``."""
        _check_region(code)
        return cls((("region", code), *_RESTART[everywhere]))

    @classmethod
    def time_zone(cls, name: str) -> "VMCondition":
        """Such as ``Europe/Kyiv``."""
        return cls((("timeZone", name),))

    @classmethod
    def time(cls, text: str) -> "VMCondition":
        """The clock goes on from here: ``2027-03-28 01:59:50`` in the time zone of the VM, ``2027-03-28T00:59:50Z``, or from the right time on
        ``+30d``, ``-2h``. Every test begins at this moment again."""
        return cls((("time", text),))

    @classmethod
    def free_space(cls, megabytes: int) -> "VMCondition":
        """How much is left on the disk, at least 100."""
        if megabytes < LEAST_SPACE:
            raise ValueError(f"{megabytes} MB is too little: macOS and the guest tools need {LEAST_SPACE} MB. For a disk that is full to the last byte give the application a small disk image of its own.")
        return cls((("freeSpace", int(megabytes) * 1_000_000),))

    @classmethod
    def appearance(cls, name: str) -> "VMCondition":
        """``"light"``, ``"dark"``, or ``"auto"`` by the time of the day."""
        return cls((("appearance", _one_of("appearance", name, APPEARANCES)),))

    @classmethod
    def accent(cls, color: str) -> "VMCondition":
        """``"blue"``, ``"graphite"``, ``"multicolor"`` and the others of System Settings."""
        return cls((("accent", _one_of("accent color", color, ACCENTS)),))

    @classmethod
    def text_corrections(cls, on: bool) -> "VMCondition":
        """Whether macOS corrects what is typed: capital letters, spelling, quotes.

        ``False`` keeps a text of ``type`` as it is, in applications that start from then on.
        """
        return cls((("textCorrections", on),))

    @classmethod
    def more_contrast(cls, on: bool = True) -> "VMCondition":
        return cls((("moreContrast", on),))

    @classmethod
    def less_motion(cls, on: bool = True) -> "VMCondition":
        return cls((("lessMotion", on),))

    @classmethod
    def less_transparency(cls, on: bool = True) -> "VMCondition":
        return cls((("lessTransparency", on),))

    @classmethod
    def text_size(cls, size: str) -> "VMCondition":
        """``"small"``, ``"standard"``, ``"large"`` or ``"huge"``, from macOS 14 on, for applications that follow it."""
        return cls((("textSize", _one_of("text size", size, TEXT_SIZES)),))

    def __str__(self) -> str:
        """The same for the same condition in every run."""
        return " ".join("restart" if k == "restart" else f"{k}={str(v).lower() if isinstance(v, bool) else v}" for k, v in self._change)


_RESTART: Mapping[bool, Tuple[Tuple[str, Any], ...]] = {False: (), True: (("restart", True),)}


def together(conditions: Sequence[VMCondition]) -> Change:
    return {k: v for c in conditions for k, v in c._change}


def check(conditions: Sequence[VMCondition]) -> Tuple[VMCondition, ...]:
    for c in conditions:
        if not isinstance(c, VMCondition):
            raise TypeError(f'A condition is a viytest.VMCondition, such as VMCondition.language("uk"), not {c!r}.')
    return tuple(conditions)


@dataclass(frozen=True)
class ConditionState:
    """How it is in the VM, read from macOS there. What could not be read is None, and ``unknown`` says why."""

    language: Optional[str] = None
    region: Optional[str] = None
    time_zone: Optional[str] = None
    #: In the time zone of the VM.
    time: Optional[str] = None
    #: Seconds from the right time; behind it when negative. None when it is right.
    ahead: Optional[float] = None
    #: Whether macOS there sets its clock by the network.
    network_time: Optional[bool] = None
    #: In bytes, like the next two.
    free_space: Optional[int] = None
    disk_size: Optional[int] = None
    #: Reserved to make the free space small.
    held_space: Optional[int] = None
    appearance: Optional[str] = None
    accent: Optional[str] = None
    #: ``"on"``, ``"off"``, or ``"partly"`` when only some of them are switched off.
    text_corrections: Optional[str] = None
    more_contrast: Optional[bool] = None
    less_motion: Optional[bool] = None
    less_transparency: Optional[bool] = None
    text_size: Optional[str] = None
    #: Those that a reset takes back.
    changed: Tuple[str, ...] = ()
    #: Finder, the menu bar and other parts of macOS that run still have another language or region.
    restart_pending: Optional[bool] = None
    unknown: Mapping[str, str] = field(default_factory=dict)

    @classmethod
    def decode(cls, d: Mapping[str, Any]) -> "ConditionState":
        known = {_snake(k): v for k, v in d.items() if _snake(k) in cls.__dataclass_fields__}
        known["changed"] = tuple(map(_snake, d.get("changed", ())))
        known["unknown"] = {_snake(k): v for k, v in d.get("unknown", {}).items()}
        return cls(**known)


def _snake(name: str) -> str:
    return re.sub("[A-Z]", lambda m: "_" + m[0].lower(), name)


class Memory:
    """What the tests of a machine have to take back."""

    def __init__(self) -> None:
        #: Of ``viytest.vm(…)``.
        self.base: Change = {}
        #: A test changed something, and whether that needed a restart.
        self.touched = self.restart = False

    @property
    def back(self) -> Optional[Change]:
        """What makes it so again for the next test; None when nothing has to be done."""
        if self.touched:
            return {**self.base, "reset": True, **({"restart": True} if self.restart else {})}
        # Without a test that changed something only the clock went on.
        return {"time": self.base["time"]} if "time" in self.base else None


class Conditions:
    """What applications find around them in the machine. Everything that a test changes here goes back before the next one."""

    def __init__(self, vm: "VM") -> None:
        self._vm = vm

    @step
    def set(self, *conditions: VMCondition) -> None:
        """``vm.conditions.set(VMCondition.free_space(300))``. Fails when one of them could not be set."""
        c, memory = together(check(conditions)), self._vm._condition_memory
        # Before the change: a part of it may have been done when it fails.
        memory.touched = True
        memory.restart = memory.restart or "restart" in c
        change(self._vm, c)

    @step
    def reset(self) -> None:
        """As ``viytest.vm(…, conditions=…)`` made it."""
        back(self._vm)

    @step
    def current(self) -> ConditionState:
        """How it is now, read from macOS in the VM."""
        return ConditionState.decode(self._vm._call("vm.conditions", timeout=60)["state"])


def apply(conditions: Sequence[VMCondition], vm: "VM") -> None:
    """For a machine that is ready, before its first test, and again after a saved state: what is so already stays, and a time begins anew."""
    if conditions:
        base = together(conditions)
        change(vm, base)
        vm._condition_memory.base = base


def back(vm: "VM") -> None:
    c = vm._condition_memory.back
    if c is not None:
        change(vm, c)
        vm._condition_memory.touched = vm._condition_memory.restart = False


def change(vm: "VM", c: Change) -> None:
    vm._mark()
    # The last four, and maybe a reset, are done in System Settings.
    slow = c.get("reset") or any(k in c for k in NAMES[-4:])
    try:
        r = vm._call("vm.conditions_set", c, timeout=420 if c.get("restart") else 240 if slow else 120)
    except ViyError as e:
        if e.code != "tools_outdated":
            raise
        raise VMTestError(str(e), e) from None
    if r.get("restarted"):
        vm._wait_for_address()
        vm._remember_programs()
        vm._mark()
    failed = [failure(s) for s in r["steps"] if s["outcome"] == "failed"]
    if failed:
        raise VMTestError(f"macOS {vm.os} did not take every condition. {'. '.join(failed)}")


def failure(s: Mapping[str, Any]) -> str:
    return f"{_snake(s['name']).replace('_', ' ')}: FAILED, {s.get('problem') or 'no reason was given'}"
