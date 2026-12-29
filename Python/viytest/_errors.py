"""Errors, and the way a failure gets the line of the test.

``__tracebackhide__`` stands in every module of the library: pytest then leaves its frames out, and the last line that it
shows is the step in the test.
"""
from __future__ import annotations

import functools
import sys
from typing import Any, Callable, Optional, TypeVar, cast

__tracebackhide__ = True


class ViyError(Exception):
    """An error of ViyVM itself. ``code`` is for programs, such as ``guest_not_connected``; ``hint`` says what to do."""

    def __init__(self, code: str, message: str, hint: Optional[str] = None) -> None:
        super().__init__(message)
        self.code, self.message, self.hint = code, message, hint

    def __str__(self) -> str:
        return f"{self.code}: {self.message}" + (f" ({self.hint})" if self.hint else "")

    @classmethod
    def decode(cls, d: Any) -> "ViyError":
        return cls(d.get("code", "internal"), d.get("message", ""), d.get("hint"))


class VMTestError(Exception):
    """Why a step of a test did not work. ``cause`` is the error of ViyVM behind it, if there is one."""

    def __init__(self, message: str, cause: Optional[ViyError] = None) -> None:
        super().__init__(message)
        self.message, self.cause = message, cause


for _c in (ViyError, VMTestError):
    _c.__module__ = "viytest"


def shown(e: Exception) -> str:
    """What is wrong, in one line for the output."""
    return e.message if isinstance(e, (ViyError, VMTestError)) else str(e)


def told(e: ViyError) -> str:
    if e.code == "person_in_control":
        return "A person controls the VM in its window, so the test was stopped."
    if e.code == "tools_outdated":
        return "The guest tools in the image are too old and don't know the identifiers of elements. Update them: viy tools update."
    if e.code == "accessibility_not_granted":
        return "This image has no Accessibility permission, so its elements can't be seen. Use an image that has it, for example …-ax."
    if e.code == "network_control_off":
        return "The VM was started without network control. Add network=True to viytest.vm(…)."
    if e.code == "unmapped_character":
        return f"{e.message} type enters only what the keyboard layout has; for the rest there are paste and set."
    return str(e)


F = TypeVar("F", bound=Callable[..., Any])


def step(f: F) -> F:
    """For what a test calls: whatever goes wrong inside comes out as one ``VMTestError`` without the errors before it."""

    @functools.wraps(f)
    def run(*args: Any, **kwargs: Any) -> Any:
        try:
            return f(*args, **kwargs)
        except VMTestError as e:
            e.__cause__, e.__suppress_context__ = None, True
            raise
        except ViyError as e:
            raise VMTestError(told(e), e) from None

    return cast(F, run)


def _to_stderr(text: str) -> None:
    print(text, file=sys.stderr, flush=True)


#: Where news go that a person should see at once; the plugin puts its own here.
news: Callable[[str], None] = _to_stderr


def say(text: str) -> None:
    news(f"viytest: {text}")


def seconds(s: float) -> str:
    """``10 s``, ``0.5 s``."""
    return f"{int(s) if s == int(s) else float(s)} s"
