"""What this Mac has for the tests: ViyVM.app, the images, and the turn for the one machine of tests."""
from __future__ import annotations

import fcntl
import json
import os
import subprocess
import threading
import time
from pathlib import Path
from typing import IO, Any, Callable, Dict, List, Mapping, NamedTuple, Optional, Sequence, Tuple

from ._errors import ViyError, VMTestError, say, seconds
from ._types import OSVersion
from ._version import __version__

__tracebackhide__ = True

_VIY = "Contents/Helpers/ViyVM Runner.app/Contents/MacOS/viy"
_FIND = 'ObjC.import("AppKit"); const u = $.NSWorkspace.sharedWorkspace.URLForApplicationWithBundleIdentifier("com.machscout.viyvm"); u.isNil() ? "" : u.path.js'
#: How ``viy`` ends the line that it writes when the folder with the machines does not open: macOS may be asking about it at the screen.
_WAITS = "viy waits for that."


class ImageInfo(NamedTuple):
    name: str
    os: Optional[OSVersion]
    #: Changes when its disk does.
    stamp: Tuple[str, ...]


class Host:
    def __init__(self, viy: Path, patience: float, mac: Optional[str] = None) -> None:
        self.viy = viy
        #: Seconds to wait for a free place.
        self.patience = patience
        #: Set when VIY_MAC names another Mac: the machines run there, and here ``viy`` speaks with it.
        self.mac = mac
        self._far = _Far(viy) if mac else None
        self._look: Optional[List[str]] = None
        #: What this run has seen of each saved desktop, for ``start="saved"``.
        self.past: Dict[str, Any] = {}

    _known: Dict[Tuple[Optional[str], ...], "Host"] = {}

    @classmethod
    def here(cls) -> "Host":
        """One for the whole process, also for what a test file asks while pytest reads it."""
        key = tuple(os.environ.get(k) for k in ("VIY_APP", "VIY_MAC", "VIY_TEST_WAIT"))
        if key not in cls._known:
            cls._known[key] = cls.find()
        return cls._known[key]

    @classmethod
    def find(cls, environment: Mapping[str, str] = os.environ) -> "Host":
        path = environment.get("VIY_APP") or subprocess.run(["/usr/bin/osascript", "-l", "JavaScript", "-e", _FIND], capture_output=True, text=True, start_new_session=True).stdout.strip()
        if not path:
            raise VMTestError("ViyVM.app was not found. Open it once on this Mac, or say in VIY_APP where it is.")
        viy = Path(path).expanduser().absolute() / _VIY
        if not os.access(viy, os.X_OK):
            raise VMTestError(f"{path} is not ViyVM.app: there is no viy in it.")
        version = subprocess.run([str(viy), "--version"], capture_output=True, text=True, start_new_session=True).stdout.strip()
        # Only the last number may differ.
        a, b = OSVersion.parse(version), OSVersion.parse(__version__)
        if a is None or b is None or a[:2] != b[:2]:
            raise VMTestError(f"viytest {__version__} and {path} ({version or 'unknown version'}) are of different versions. Use the same version of both.")
        try:
            patience = float(environment.get("VIY_TEST_WAIT") or 300)
        except ValueError:
            patience = 300
        return cls(viy, patience, environment.get("VIY_MAC") or None)

    @property
    def there(self) -> str:
        """What a person adds to a command about a machine of these tests."""
        return f" --mac {self.mac}" if self.mac else ""

    def run(self, *words: str) -> Any:
        """A command about machines and its answer, done here or on the Mac of VIY_MAC."""
        return self._far.ask(words) if self._far else self._run(words)

    def ask(self, question: str, **about: Any) -> Any:
        """What ``viy`` knows of files of this Mac, and of what was read in a VM. Always here."""
        return self._run(("test-machine", "ask"), json.dumps({question: about}))

    @property
    def look_command(self) -> List[str]:
        """Tells in the VM what is installed there; the same for all."""
        if self._look is None:
            self._look = self.ask("lookCommand")
        return self._look

    def _run(self, words: Sequence[str], given: str = "") -> Any:
        errors: List[str] = []

        def listen(lines: IO[str]) -> None:
            for line in lines:
                # Told while viy still waits: in a CI agent nobody sees the question of macOS.
                if line.rstrip().endswith(_WAITS):
                    say(line.strip())
                else:
                    errors.append(line)

        read, write = os.pipe()
        with open(read, encoding="utf-8", errors="replace") as lines:
            listener = threading.Thread(target=listen, args=(lines,), daemon=True)
            listener.start()
            try:
                # A session of its own, so that Ctrl-C reaches only the tests, and they clean up.
                r = subprocess.run([str(self.viy), *words, "--json"], input=given, stdout=subprocess.PIPE, stderr=write, text=True, start_new_session=True)
            finally:
                os.close(write)
                listener.join()
        if r.returncode == 0:
            return json.loads(r.stdout)
        said = "".join(errors).strip()
        try:
            error = _error(json.loads(said)["error"])
        except (ValueError, KeyError, TypeError):
            error = ViyError("internal", f"viy {words[0]} ended with {r.returncode}: {said or 'no word of why'}")
        raise error

    def images(self) -> List[ImageInfo]:
        return [ImageInfo(d["name"], OSVersion.parse(d.get("os")), tuple(d["stamp"])) for d in self.run("test-machine", "look")["images"]]

    def sweep(self) -> None:
        """Deletes machines whose tests are gone, for example killed."""
        try:
            said = self.run("test-machine", "sweep")["said"]
        except ViyError as e:
            said = [f"could not look for machines of earlier runs: {e}"]
        for line in said:
            say(line)

    def lock(self) -> "TestLock":
        # Asked for the lock over there only with that of this Mac: the one there is of the whole process.
        more = (lambda: bool(self.run("lock")["ok"])) if self.mac else None
        return TestLock.take(Path(self.run("test-machine", "look")["lock"]), self.patience, self.mac or "this Mac", more, (lambda: self.run("unlock")) if self.mac else None)


def _error(d: Any) -> Exception:
    """A sentence about a step of a test is shown as it is."""
    return VMTestError(d["message"]) if d.get("code") == "test_step" else ViyError.decode(d)


class _Far:
    """``viy test-machine far``, which holds the machines on another Mac: they switch themselves off when it ends, and it ends with these tests."""

    def __init__(self, viy: Path) -> None:
        self._viy = viy
        self._process: Optional["subprocess.Popen[str]"] = None
        #: Answers that nobody waited for, after Ctrl-C.
        self._owed = 0

    def ask(self, words: Sequence[str]) -> Any:
        if self._process is None or self._process.poll() is not None:
            self._process, self._owed = subprocess.Popen([str(self._viy), "test-machine", "far"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, start_new_session=True), 0
        p = self._process
        assert p.stdin and p.stdout
        self._owed += 1
        try:
            p.stdin.write(json.dumps(list(words)) + "\n")
            p.stdin.flush()
            line = "\n"
            while self._owed and line:
                line = p.stdout.readline()
                self._owed -= 1
        except BrokenPipeError:
            line = ""
        if not line:
            raise ViyError("vm_failed", f"viy test-machine far ended with {p.wait()}.")
        answer = json.loads(line)
        if answer.get("error"):
            raise _error(answer["error"])
        return answer.get("value")


class TestLock:
    """Lets one process at a time have a test machine: two of them slow each other down until times run out.

    ViyTest takes the same file. With pytest-xdist the workers wait here for each other; as long as another worker of the same run gets on
    with its tests, that time is not counted. For this the file has the name of the run in it, and is touched at each test.
    """

    __test__ = False

    def __init__(self, fd: int, end: Optional[Callable[[], object]] = None) -> None:
        self._fd, self._end = fd, end

    @classmethod
    def take(cls, path: Path, patience: float, place: str = "this Mac", more: Optional[Callable[[], bool]] = None, end: Optional[Callable[[], object]] = None) -> "TestLock":
        """``more`` is asked too before the lock is ours, and ``end`` is called when it is given back."""
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        try:
            fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
        except OSError as e:
            raise VMTestError(f"Can't open {path}: {e.strerror}.") from None
        run, until, told, mine = os.environ.get("PYTEST_XDIST_TESTRUNUID", ""), time.time() + patience, False, False
        try:
            while True:
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    mine = True
                    if more is None or more():
                        break
                except BlockingIOError:
                    pass
                sibling = not mine and run != "" and os.pread(fd, 200, 0).decode(errors="replace") == run
                if time.time() >= (max(until, os.fstat(fd).st_mtime + patience) if sibling else until):
                    raise VMTestError(f"Other tests did not free the test VM in {seconds(patience)}. VIY_TEST_WAIT sets how long to wait."
                                      + (" It was a worker of this run: keep the tests of one machine together with --dist loadscope." if sibling else ""))
                if not told:
                    told = True
                    say(f"waiting: other tests on {place} use the test VM")
                time.sleep(0.5)
            os.ftruncate(fd, 0)
            os.pwrite(fd, run.encode(), 0)
        except BaseException:
            os.close(fd)
            raise
        return cls(fd, end)

    def touch(self) -> None:
        os.utime(self._fd)

    def release(self) -> None:
        fd, self._fd = self._fd, -1
        if fd < 0:
            return
        try:
            if self._end:
                self._end()
        except ViyError:
            # The connection is gone, and the lock with it.
            pass
        finally:
            os.close(fd)
