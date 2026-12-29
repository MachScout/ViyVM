"""The decisions of ``start="saved"``, with machines that are only words. The same as in SavedStartTests of ViyTest."""
from __future__ import annotations

from typing import Any, List, Optional

import pytest

from viytest import ViyError, VMTestError
from viytest._saved import NotSaved, Past, SavedStart

SILENT = ViyError("guest_not_connected", "The guest tools did not answer.")
REFUSED = ViyError("vm_failed", "The saved state can't be resumed: invalid argument")


class World:
    """What there is, and what was done with it."""

    def __init__(self, image: Optional[str] = None, trouble: Any = (), locked: bool = False, make_fails: Optional[str] = None) -> None:
        self.image, self.trouble, self.locked, self.make_fails = image, list(trouble), locked, make_fails
        self.done: List[str] = []
        self.told: List[str] = []
        self.past = Past()

    def machine(self, past: Optional[Past] = None) -> Any:
        self.done, self.told = [], []

        def do(what: str, answer: str) -> str:
            self.done.append(what)
            return answer

        def make() -> str:
            self.done.append("make")
            if self.make_fails:
                raise NotSaved(self.make_fails)
            self.image = "ready"
            return "ready"

        def resume(image: str) -> str:
            self.done.append("resume")
            if self.trouble:
                raise self.trouble.pop(0)
            return f"resumed {image}"

        def discard(image: str) -> None:
            self.done.append("discard")
            self.image = None

        s: SavedStart[str] = SavedStart(past or self.past, lambda: self.locked, lambda: self.image, make, resume, lambda: do("boot", "booted"), discard, self.told.append)
        return s.machine(), self.done


def test_the_first_machine_makes_it_and_all_go_on_from_it() -> None:
    w = World()
    assert w.machine() == ("resumed ready", ["make", "resume"])
    assert w.machine() == ("resumed ready", ["resume"]) and not w.told


def test_a_locked_mac_boots_and_makes_nothing() -> None:
    w = World(locked=True)
    assert w.machine() == ("booted", ["boot"])
    assert w.told == ["booting instead of going on from a saved desktop: the screen of this Mac is locked, and a saved desktop goes on only while it is unlocked"]
    w.locked = False
    assert w.machine()[0] == "resumed ready"


def test_what_could_not_be_saved_is_not_tried_again_in_this_run() -> None:
    w = World(make_fails="the disk is full")
    assert w.machine() == ("booted", ["make", "boot"])
    assert len(w.told) == 1 and w.told[0].endswith("the desktop was not saved, so all machines of this run boot: the disk is full")
    assert w.machine() == ("booted", ["boot"]) and not w.told
    # Another image has its own luck.
    w.make_fails = None
    assert w.machine(Past())[0] == "resumed ready"


def test_a_refused_state_is_thrown_away_and_made_anew_once() -> None:
    w = World("ready", [REFUSED, REFUSED])
    assert w.machine() == ("booted", ["resume", "discard", "boot"])
    assert "invalid argument The saved desktop is thrown away, the next machine makes a new one" in w.told[0]
    # The new one is refused too: something else is wrong, and every try costs a minute.
    assert w.machine() == ("booted", ["make", "resume", "discard", "boot"])
    assert "It was saved in this run, so there is no second try: all machines of this run boot" in w.told[0]
    assert w.machine() == ("booted", ["boot"])


def test_silent_guest_tools_are_chance_once_and_a_bad_state_twice() -> None:
    w = World("ready", [SILENT])
    assert w.machine() == ("booted", ["resume", "boot"]) and len(w.told) == 1
    assert w.machine() == ("resumed ready", ["resume"])
    w.trouble = [SILENT, SILENT]
    assert w.machine() == ("booted", ["resume", "boot"])
    assert w.machine() == ("booted", ["resume", "discard", "boot"])
    assert w.machine() == ("resumed ready", ["make", "resume"])


def test_the_state_is_not_to_blame_for_everything() -> None:
    w = World("ready", [ViyError("identity_in_use", '"kept" is running with the same network address.')] * 3)
    for _ in range(3):
        assert w.machine() == ("booted", ["resume", "boot"]) and "kept" in w.told[0]
    assert w.machine()[0] == "resumed ready"
    # No place for a VM: a boot would find none either.
    w.trouble = [VMTestError("No place", ViyError("vm_limit", "two"))]
    with pytest.raises(VMTestError):
        w.machine()
    assert w.done == ["resume"]
    w.trouble = [KeyboardInterrupt()]
    with pytest.raises(KeyboardInterrupt):
        w.machine()
    assert w.done == ["resume"]


def test_a_boot_that_fails_is_a_fault() -> None:
    def make() -> str:
        raise ViyError("bad_vm", "no nvram")

    with pytest.raises(ViyError):
        SavedStart(Past(), lambda: False, lambda: None, make, lambda i: i, lambda: "booted", lambda i: None, lambda t: None).machine()
