"""The marks that a test file writes over its classes and functions."""
from __future__ import annotations

from typing import Optional, Sequence, Union

import pytest

from ._conditions import VMCondition, check
from ._machine import Image, MachineSpec, Steps, image_of

__tracebackhide__ = True

_FRESH = ("once", "after_failure", "each_test")
_STARTS = ("boot", "saved")


def vm(image: Union[str, Image], *, fresh: str = "once", keep_on_failure: bool = False, network: bool = False, record: bool = False, start: str = "boot",
       conditions: Sequence[VMCondition] = (), between: Optional[Steps] = None) -> pytest.MarkDecorator:
    """A machine for everything inside: a new copy of the image, deleted at the end. A test gets it from the fixture ``vm``.

    Over a class, or in ``pytestmark`` for a whole file, all tests inside share it; over a function that function has it alone. The innermost
    one counts. Tests go one after another, because the screen and the focus are one, and between them the applications that they opened are
    ended, and the rules for the network and the conditions that they changed are taken away.

    :param fresh: ``"each_test"`` gives every test a new machine, ``"after_failure"`` only the test after a failed one.
    :param keep_on_failure: the machine of the first failure is saved, and ``viy start`` goes on from there. A person deletes it.
    :param network: control over the network, for ``vm.network``, connections and lookups.
    :param record: a film of every test in its report.
    :param start: ``"saved"`` goes on from a desktop that was saved when it was ready, in seconds. The first run saves it, which takes one to three minutes, and
        it is saved anew when something it rests on has changed. When it can't go on, the machine boots, and the output says why. All machines begin in the
        same moment: with the same boot session, processes, open files and identity.
    :param conditions: what applications find around them, such as ``[viytest.VMCondition.language("uk")]``. A test may change them; the next one has these again.
    :param between: runs before each test but the first on a machine, after its applications were ended.
    """
    if fresh not in _FRESH:
        raise ValueError(f"fresh is one of {', '.join(_FRESH)}, not {fresh!r}.")
    if start not in _STARTS:
        raise ValueError(f"start is one of {', '.join(_STARTS)}, not {start!r}.")
    return pytest.mark.vm(MachineSpec(image_of(image), fresh, keep_on_failure, network, record, between, start, check(conditions)))


def macos(at_least: int, at_most: Optional[int] = None) -> pytest.MarkDecorator:
    """Only for these versions of macOS: ``macos(27)`` for 27 and newer, ``macos(13, 14)`` for 13 and 14. On others the test is skipped.

    The version comes from the description of the image of ``viytest.vm(…)``; no machine is started for it.
    """
    return pytest.mark.macos(at_least, at_most)
