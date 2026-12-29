"""Versions of an application, read from its files on this Mac. ``viy`` unpacks and compares them, with the code that ViyTest uses too."""
from __future__ import annotations

import os
from pathlib import Path
from typing import Any, Iterator, List, Optional, Sequence, Union, overload
from urllib.parse import unquote, urlparse

from ._errors import say
from ._host import Host

__tracebackhide__ = True

PathLike = Union[str, "os.PathLike[str]"]


def _path(url: str) -> Path:
    return Path(unquote(urlparse(url).path))


class AppVersion:
    """One version of an application: an ``.app``, or a ``.zip``, ``.dmg`` or ``.pkg`` with one in it. Nothing of it is run on this Mac.

    ``ids`` are bundle identifiers; they choose the application when there are several in the file.
    """

    def __init__(self, file: PathLike, *ids: str) -> None:
        self._json = _read(file, ids, False)["versions"][0]

    @classmethod
    def _of(cls, json: Any) -> "AppVersion":
        v = cls.__new__(cls)
        v._json = json
        return v

    @property
    def file(self) -> Path:
        """As it was found."""
        return _path(self._json["file"])

    @property
    def app(self) -> Path:
        """The application itself; a copy out of the archive, if it was in one."""
        return _path(self._json["app"])

    @property
    def installer(self) -> Optional[Path]:
        """The package that installs it, if it comes in one."""
        return _path(self._json["installer"]) if self._json.get("installer") else None

    @property
    def path(self) -> str:
        """Where it is in the VM after ``vm.install``."""
        return str(self._json["path"])

    @property
    def id(self) -> str:
        return str(self._json["id"])

    @property
    def version(self) -> str:
        """``CFBundleShortVersionString``."""
        return str(self._json["version"])

    @property
    def build(self) -> str:
        """``CFBundleVersion``."""
        return str(self._json["build"])

    @property
    def team(self) -> Optional[str]:
        """Of the certificate that it is signed with; None without one."""
        team: Optional[str] = self._json["signature"].get("team")
        return team

    @property
    def name(self) -> str:
        return Path(self.path).stem

    @property
    def __name__(self) -> str:
        # pytest calls a test with parameters by this: test_updates[Notes 1.9].
        return str(self)

    def permissions_lost(self, *, since: "AppVersion") -> Optional[str]:
        """Why permissions given to the older version, and what it keeps in the Keychain, are not for this one; None when macOS takes it for the
        same application. Needs no VM."""
        why: Optional[str] = Host.here().ask("permissionsLost", old=since._json, new=self._json)
        return why

    def __str__(self) -> str:
        return f"{self.name} {self.version}" + (f" ({self.build})" if self.build and self.build != self.version else "")

    def __repr__(self) -> str:
        return f"<AppVersion {self}, {self.file.name}>"

    def __eq__(self, other: object) -> bool:
        return isinstance(other, AppVersion) and other._json == self._json

    def __hash__(self) -> int:
        return hash((self._json["file"], self.id, self.version, self.build))


class AppVersions(Sequence[AppVersion]):
    """The versions of an application in a folder and in the folders inside, from the oldest to the newest.

    They can be the parameters of a test: ``@pytest.mark.parametrize("old", viytest.AppVersions("releases").last(3))``. An archive without an
    application is left out. ``ids`` are needed only when there are several applications, or when the identifier has changed since.
    """

    def __init__(self, folder: PathLike, *ids: str) -> None:
        answer = _read(folder, ids, True)
        for line in answer["said"]:
            say(line)
        self._all = [AppVersion._of(j) for j in answer["versions"]]

    @overload
    def __getitem__(self, i: int) -> AppVersion: ...
    @overload
    def __getitem__(self, i: slice) -> List[AppVersion]: ...
    def __getitem__(self, i: Union[int, slice]) -> Union[AppVersion, List[AppVersion]]:
        return self._all[i]

    def __len__(self) -> int:
        return len(self._all)

    def __iter__(self) -> Iterator[AppVersion]:
        return iter(self._all)

    @property
    def oldest(self) -> AppVersion:
        return self._all[0]

    @property
    def newest(self) -> AppVersion:
        return self._all[-1]

    def last(self, n: int) -> List[AppVersion]:
        """The newest of them; all, if there are not so many."""
        return self._all[-n:] if n > 0 else []


def _read(path: PathLike, ids: Sequence[str], all_: bool) -> Any:
    return Host.here().ask("versions", path=str(Path(path).expanduser().absolute()), ids=list(ids), all=all_)
