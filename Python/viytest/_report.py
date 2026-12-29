"""What a test leaves for whoever reads its result: files in a folder of its own."""
from __future__ import annotations

import os
import re
import tempfile
from pathlib import Path
from typing import Any, Callable, List, Optional

from ._connection import Runner
from ._errors import say
from ._types import ElementInfo, WindowInfo, connection_line, event_line, lookup_line
from ._vm import VM, State, _all_elements

__tracebackhide__ = True

#: Where the threads of the guest tools in the user's session wait, and those of the services of macOS that they ask: also in the kernel, and
#: how long ago each ran last. The other half of the tools runs as root and still answers.
_AGENT = r"""
date; uptime; ps -Axo pcpu,stat,etime,comm -r | head -12
d=$(mktemp -d); /usr/sbin/spindump -notarget 1 -o $d/all.txt 2>&1 | grep -i error
awk '/^Process: /{on = $2 ~ /^(ViyGuestTools|WindowServer|launchservicesd|tccd)$/} on' $d/all.txt | head -c 900000; rm -rf $d
"""


class Folder:
    """Files of one test. The folder is made with the first of them."""

    def __init__(self, root: Path, test: str) -> None:
        self._root, self._test = root, re.sub(r"[^\w.\-]+", "-", test.replace("::", ".").replace("/", ".")).strip("-")[-120:]
        self._folder: Optional[Path] = None
        self.files: List[Path] = []

    def add(self, name: str, data: bytes) -> Path:
        if self._folder is None:
            n = 1
            while True:
                # The same test may run once more into the same folder.
                self._folder = self._root / (self._test if n == 1 else f"{self._test}-{n}")
                try:
                    self._folder.mkdir(parents=True)
                    break
                except FileExistsError:
                    n += 1
        name, n = re.sub(r"[/\0]", "-", name), 1
        file = self._folder / name
        while file.exists():
            n += 1
            file = self._folder / f"{Path(name).stem}-{n}{Path(name).suffix}"
        file.write_bytes(data)
        self.files.append(file)
        return file


class Report:
    def __init__(self, vm: VM, runner: Runner, record: bool, add: Callable[[str, bytes], None]) -> None:
        # The runner is a connection of its own: the one of the test may still wait for an answer.
        self._vm, self._runner, self._record, self._add = vm, runner, record, add
        self._events, self._network_log = vm._events, vm._network_log
        self._film: Optional[Path] = None
        self._silent = False

    def begin(self) -> None:
        if not self._record:
            return
        film = Path(tempfile.gettempdir()) / f"{self._vm.name}-{os.urandom(4).hex()}.mp4"
        try:
            self._runner.call("vm.record_start", {"path": str(film)})
            self._film = film
        except Exception as e:
            say(f"the recording did not start: {e}")

    def end_film(self) -> None:
        film, self._film = self._film, None
        if film is None:
            return
        try:
            self._runner.call("vm.record_stop", timeout=60)
            self._add("film.mp4", film.read_bytes())
        except Exception as e:
            say(f"the recording was not written: {e}")
        finally:
            film.unlink(missing_ok=True)

    def failed(self) -> None:
        # The film ends where the test ended, not after all that is read here.
        self.end_film()
        parts = [("screen.png", self._screen), ("state.txt", self._state), ("agent.txt", self._agent), ("elements.txt", self._elements), ("events.txt", self._happened)]
        if self._vm._has_network:
            parts.append(("connections.txt", self._connections))
        for name, read in parts:
            # Each part alone: when elements can't be read, the picture is still worth a lot.
            try:
                data = read()
                if data is not None:
                    self._add(name, data)
            except Exception as e:
                self._add(name + ".error.txt", f"{e}\n".encode())

    def _call(self, method: str, params: Any = None, timeout: float = 30) -> Any:
        return self._runner.call(method, params, timeout).result

    def _screen(self) -> bytes:
        return self._runner.call("vm.screenshot", {}, 20).data or b""

    def _state(self) -> bytes:
        s = State.decode(self._call("vm.state", {"all": True}))
        self._silent = "windows" in s.unavailable
        # The picture lies beside it, and would be taken for the present.
        old = [] if s.frozen is None else [f"the picture of the screen is {int(s.frozen)} s old: macOS there goes on, but no new one comes"]
        return _text([f"VM {self._vm.name}, made from {self._vm.image}, macOS {self._vm.os}", *old, f"in front: {s.active_app.name if s.active_app else '-'}",
                      f"applications: {'?' if s.apps is None else ', '.join(a.name for a in s.apps)}", "windows, front to back:",
                      *(w.line for w in s.windows or () if w.on_screen is not False), *(f"no {k}: {v}" for k, v in sorted(s.unavailable.items()))])

    def _agent(self) -> Optional[bytes]:
        """The machine is gone after the test, and with it all that could tell why its guest tools fell silent."""
        if not self._silent:
            return None
        r = self._call("vm.exec_root", {"shell": _AGENT, "timeout": 60, "root": True}, 80)
        return f"{r['output']}{r['errors']}".encode()

    def _elements(self) -> bytes:
        return _text(_element_lines(self._call("vm.elements", {"scope": "screen", "identified": True, "limit": 5000, "seconds": 10}, 60)))

    def _happened(self) -> bytes:
        """Only of this test, the latest 500."""
        all_, since = [], self._events
        for _ in range(50):
            page = self._call("vm.events", {"limit": 1000, **({} if since is None else {"since": since})})
            all_ += page["events"]
            since = page["cursor"]
            if not page["remaining"]:
                break
        return _text([event_line(e) for e in all_[-500:]])

    def _connections(self) -> bytes:
        page = self._call("vm.net_log", {"limit": 500, **({} if self._network_log is None else {"since": self._network_log})})
        return _text([*map(connection_line, page["connections"]), *map(lookup_line, page["lookups"])])


def _text(lines: List[str]) -> bytes:
    return ("\n".join(lines) + "\n").encode()


def _element_lines(d: Any) -> List[str]:
    out: List[str] = []
    if d.get("window"):
        w = WindowInfo.decode(d["window"])
        out.append(f"{w.id}  {w.app.name}" + ("" if w.title is None else f'  "{w.title}"'))
    elif d.get("app"):
        out.append(d["app"]["name"])
    own: List[ElementInfo] = _all_elements({**d, "floating": None})
    out += [e.line for e in own]
    if d.get("truncated"):
        out.append(f"incomplete, limited by: {', '.join(d['truncated'])}")
    out += [f"does not answer: {a['name']}" for a in d.get("unresponsive") or ()]
    for f in d.get("floating") or ():
        out += ["above it:", *_element_lines(f)]
    return out
