"""Decides when a desktop is saved, when it is thrown away, and when a machine boots instead. The same as ``SavedStart`` in ViyTest.

What it does with machines is given to it, so that the decisions can be tried without them.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Callable, Dict, Generic, Optional, TypeVar

from ._errors import ViyError, VMTestError, say, shown

__tracebackhide__ = True

M = TypeVar("M")


class NotSaved(Exception):
    """Why a desktop could not be saved. The machine boots then."""


@dataclass
class Past:
    """What this run has seen of a use."""

    made: bool = False
    gave_up: bool = False
    failures: int = 0


@dataclass
class SavedStart(Generic[M]):
    past: Past
    is_locked: Callable[[], bool]
    #: The image that is there and up to date.
    find: Callable[[], Optional[str]]
    #: Boots, saves, and gives the name of the image. Raises ``NotSaved`` when only the saving failed.
    make: Callable[[], str]
    resume: Callable[[str], M]
    boot: Callable[[], M]
    discard: Callable[[str], None]
    tell: Callable[[str], None] = field(default=say)

    def machine(self) -> M:
        if self.past.gave_up:
            return self.boot()
        # Nothing is made either: a locked Mac could not use it.
        if self.is_locked():
            return self._boot("the screen of this Mac is locked, and a saved desktop goes on only while it is unlocked")
        image = self.find()
        if image is None:
            try:
                image = self.make()
            except NotSaved as e:
                self.past.gave_up = True
                return self._boot(f"the desktop was not saved, so all machines of this run boot: {e}")
            self.past.made = True
        try:
            machine = self.resume(image)
        except (ViyError, VMTestError) as e:
            cause = e if isinstance(e, ViyError) else e.cause
            code = cause.code if cause else None
            # Without a free place a boot would only wait for one once more.
            if code == "vm_limit":
                raise
            why = shown(cause or e)
            if code == "identity_in_use":
                return self._boot(why)
            if self.is_locked():
                return self._boot("the screen of this Mac was locked")
            self.past.failures += 1
            # macOS refused it, which it will do again. Guest tools that are silent once are chance, twice in a row they are a bad state.
            if code != "vm_failed" and self.past.failures < 2:
                return self._boot(why)
            self.discard(image)
            if not self.past.made:
                return self._boot(f"{why} The saved desktop is thrown away, the next machine makes a new one")
            self.past.gave_up = True
            return self._boot(f"{why} It was saved in this run, so there is no second try: all machines of this run boot")
        self.past.failures = 0
        return machine

    def _boot(self, why: str) -> M:
        self.tell(f"booting instead of going on from a saved desktop: {why}")
        return self.boot()


def past(all_: Dict[str, Past], use: str) -> Past:
    return all_.setdefault(use, Past())
