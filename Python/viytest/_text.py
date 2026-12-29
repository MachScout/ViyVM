"""Texts compared the way Foundation does it for ViyTest. ``Shared/Samples`` has the pairs that both have to agree on."""
from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass
from typing import Any, Optional, Pattern, Union

__tracebackhide__ = True

#: Kana with a voiced mark are letters of their own.
_KEPT = "\u3099\u309a"
#: Letters that make a flag in pairs.
_FLAGS = {chr(c) for c in range(0x1F1E6, 0x1F200)}


def same(a: Optional[str], b: Optional[str]) -> bool:
    """One text may be written with composed letters and the other without."""
    if a is None or b is None:
        return a is b
    return a == b or unicodedata.normalize("NFC", a) == unicodedata.normalize("NFC", b)


def _folded(s: str) -> str:
    return unicodedata.normalize("NFD", unicodedata.normalize("NFD", s).casefold())


def is_called(s: Optional[str], word: str) -> bool:
    """Whatever the case."""
    return s is not None and _folded(s) == _folded(word)


def _bare(s: str) -> str:
    # Composed again, so that a part ends where a letter does: 하 is not a part of 한.
    return unicodedata.normalize("NFC", "".join(c for c in _folded(s) if unicodedata.category(c) != "Mn" or c in _KEPT))


def _splits(s: str, i: int) -> bool:
    """Whether a cut there would go through what a person sees as one character."""
    if not 0 < i < len(s):
        return False
    a, b = s[i - 1], s[i]
    if a in _FLAGS and b in _FLAGS:
        n = i
        while n and s[n - 1] in _FLAGS:
            n -= 1
        return (i - n) % 2 == 1
    return a + b == "\r\n" or "\u200d" in (a, b) or unicodedata.category(b) == "Mc"


def has(s: Optional[str], part: str) -> bool:
    """Whatever the case and the accents. A part of a character does not count."""
    if s is None or part == "":
        return False
    all_, wanted = _bare(s), _bare(part)
    i = all_.find(wanted)
    while i >= 0:
        if not _splits(all_, i) and not _splits(all_, i + len(wanted)):
            return True
        i = all_.find(wanted, i + 1)
    return False


@dataclass(frozen=True)
class TextMatch:
    text: Union[str, Pattern[str]]
    part: bool = False

    def fits(self, s: Optional[str]) -> bool:
        if s is None:
            return False
        if isinstance(self.text, re.Pattern):
            return self.text.search(s) is not None
        return has(s, self.text) if self.part else same(s, self.text)


def match(whole: Any, containing: Optional[str]) -> Optional[TextMatch]:
    if whole is not None and containing is not None:
        raise TypeError("Give the whole text or containing=, not both.")
    if whole is not None:
        if not isinstance(whole, (str, re.Pattern)):
            raise TypeError(f"A text or a regular expression is needed here, not {whole!r}.")
        return TextMatch(whole)
    return None if containing is None else TextMatch(containing, part=True)
