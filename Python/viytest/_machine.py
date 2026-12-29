"""Copies of an image that run for the tests, and prepared images."""
from __future__ import annotations

import hashlib
import json
import os
import random
import re
import stat
import string
import time
from contextlib import contextmanager
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any, Callable, Iterator, List, NamedTuple, Optional, Sequence, Tuple, Union

from . import _conditions, _saved
from ._conditions import VMCondition
from ._connection import Connection
from ._errors import ViyError, VMTestError, say, seconds, shown
from ._host import Host, ImageInfo, TestLock
from ._types import OSVersion
from ._vm import VM, PathLike, programs

__tracebackhide__ = True

Steps = Callable[[VM], object]


class _Preparation(NamedTuple):
    name: str
    steps: Steps
    inputs: Tuple[Path, ...]
    version: int
    network: bool


@dataclass(frozen=True)
class Image:
    """The image that machines are copied from, as ``viy list`` shows it."""

    name: str
    _preparation: Optional[_Preparation] = None

    @classmethod
    def from_environment(cls, default: str) -> "Image":
        """The image that VIY_TEST_IMAGE names, so that a CI job runs the same tests on several versions of macOS."""
        return cls(os.environ.get("VIY_TEST_IMAGE") or default)

    def prepared(self, name: str, steps: Steps, *, inputs: Sequence[PathLike] = (), version: int = 1, network: bool = False) -> "Image":
        """This image after some steps, for example with the application installed. They run once; the result stays on the disk.

        It is made anew when the image, the name, the contents of ``inputs`` or ``version`` change. A change of the steps themselves is not seen:
        raise ``version`` then.
        """
        if self._preparation:
            raise ValueError("A prepared image can't be prepared once more.")
        return replace(self, _preparation=_Preparation(name, steps, tuple(Path(i).expanduser().absolute() for i in inputs), version, network))

    def os(self, host: Host) -> OSVersion:
        """Version of macOS in it, without starting it."""
        found = self._find(host).os
        if found is None:
            raise VMTestError(f"The image {self.name} does not say which macOS it has. Start a copy of it once, so that the guest tools tell it, and make the image again.")
        return found

    def _find(self, host: Host) -> ImageInfo:
        images = host.images()
        for i in images:
            if i.name == self.name:
                return i
        raise VMTestError(f'There is no image "{self.name}"{f" on {host.mac}" if host.mac else ""}. There are: {", ".join(i.name for i in images)}.')

    @property
    def called(self) -> str:
        """What ``viy`` knows the preparation by; empty without one."""
        return f"{self._preparation.name} (Python)" if self._preparation else ""

    def ready(self, host: Host, lock: TestLock) -> str:
        """Name of the image to copy; makes the prepared one if it is not there."""
        found, p = self._find(host), self._preparation
        if p is None:
            return self.name
        key = prepared_key(self.name, found.stamp, p.name, p.inputs, p.version)
        # ViyTest may prepare an image of the same name with other steps; each of the two leaves that of the other alone.
        mark = ["--base", self.name, "--called", self.called, "--key", key]
        there = host.run("test-machine", "prepared", *mark)
        for old in there["outdated"]:
            say(f"the prepared image {old} was out of date, making a new one")
        if there.get("image"):
            return str(there["image"])
        name = f"prepared-{re.sub('[^A-Za-z0-9]', '-', p.name)[:30]}-{key[:8]}"
        say(f"preparing {name} from the image {self.name}")
        machine = Machine.start_copy(self.name, self.name, p.network, host, lock)
        try:
            p.steps(machine.vm)
            # Ends what the steps opened: a question about an unsaved document would hold the shutdown.
            machine.tidy(None)
            host.run("test-machine", "prepare", machine.vm.name, name, *mark)
        finally:
            machine.remove()
        return name


def prepared_key(image: str, disk: Sequence[str], name: str, inputs: Sequence[Path], version: int) -> str:
    h = hashlib.sha256()

    def add(*all_: object) -> None:
        for s in map(str, all_):
            h.update(f"{len(s.encode())}:{s}".encode())

    add("python", image, *disk, name, version)
    for file in inputs:
        if not file.exists():
            raise VMTestError(f"inputs: {file} is not there. Build the application before the tests.")
        add(file.name)
        root = file.resolve()
        inside: List[str] = []
        for folder, folders, files in os.walk(root):
            inside += [os.path.relpath(os.path.join(folder, n), root) for n in folders + files]
        for path in ["", *sorted(inside)]:
            at = root / path if path else root
            info = at.lstat()
            add(path, stat.S_IMODE(info.st_mode))
            if stat.S_ISLNK(info.st_mode):
                add(os.readlink(at))
            elif stat.S_ISREG(info.st_mode):
                add(info.st_size)
                with at.open("rb") as f:
                    while True:
                        part = f.read(1 << 20)
                        if not part:
                            break
                        h.update(part)
    return h.hexdigest()


@dataclass(frozen=True)
class MachineSpec:
    """Everything that ``viytest.vm(…)`` was told."""

    image: Image
    fresh: str = "once"
    keep_on_failure: bool = False
    network: bool = False
    record: bool = False
    between: Optional[Steps] = None
    start: str = "boot"
    conditions: Tuple[VMCondition, ...] = ()


class Machine:
    def __init__(self, host: Host, vm: VM, lock: TestLock, at: Union[str, List[str]]) -> None:
        #: ``at`` is where its runner answers.
        self.host, self.vm, self.lock, self.at = host, vm, lock, at

    @classmethod
    def start(cls, spec: MachineSpec, host: Host) -> "Machine":
        lock = host.lock()
        try:
            host.sweep()
            image = spec.image.ready(host, lock)

            def boot() -> "Machine":
                machine = cls.start_copy(image, spec.image.name, spec.network, host, lock)
                with _removed_on_error(machine):
                    _conditions.apply(spec.conditions, machine.vm)
                return machine

            if spec.start != "saved":
                return boot()
            if host.mac:
                say(f"booting instead of going on from a saved desktop: on {host.mac} that is not possible yet")
                return boot()
            return cls._saved(spec, image, host, lock, boot)
        except BaseException:
            lock.release()
            raise

    @classmethod
    def _saved(cls, spec: MachineSpec, image: str, host: Host, lock: TestLock, boot: Callable[[], "Machine"]) -> "Machine":
        """``image`` is the one of the person or the prepared one; ``boot`` makes a machine of it in the usual way."""
        base = spec.image.name
        # The same words make the same desktop, also for ViyTest.
        what = [image, "--base", base, *(["--called", spec.image.called] if spec.image.called else []), *(["--net"] if spec.network else []),
                *(w for c in spec.conditions for w in ("--condition", json.dumps(_conditions.together([c]), ensure_ascii=False)))]
        there: Any = None

        def find() -> Optional[str]:
            nonlocal there
            there = host.run("test-machine", "ready", *what)
            for line in there["gone"]:
                say(line)
            found: Optional[str] = there.get("image")
            return found

        def make() -> str:
            if there.get("problem"):
                raise _saved.NotSaved(there["problem"])
            say(f"saving a ready desktop of {image} for this and later runs")
            machine = boot()
            try:
                made = host.run("test-machine", "save", "--vm", machine.vm.name, *what)
            except ViyError as e:
                raise _saved.NotSaved(shown(e)) from None
            finally:
                machine.remove()
            if not made["calm"]:
                say(f"{machine.vm.name} did not come to rest, saving it as it is")
            return str(made["image"])

        def resume(ready: str) -> "Machine":
            machine = cls.start_copy(ready, base, spec.network, host, lock, saved=True)
            # They are in the saved state already. This begins a named time anew, and tells the VM what to go back to between tests.
            with _removed_on_error(machine):
                _conditions.apply(spec.conditions, machine.vm)
            return machine

        def discard(ready: str) -> None:
            try:
                host.run("test-machine", "discard", ready)
            except ViyError as e:
                say(f"could not delete {ready}: {e}")

        return _saved.SavedStart(_saved.past(host.past, " ".join(what)), lambda: bool(host.run("test-machine", "look")["locked"]), find, make, resume, boot, discard).machine()

    @classmethod
    def start_copy(cls, image: str, base: str, network: bool, host: Host, lock: TestLock, saved: bool = False) -> "Machine":
        """``image`` is what is copied, ``base`` what the person called it. With ``saved`` the image has a saved desktop, and the machine goes on from there."""
        name = f"test-{re.sub('[^A-Za-z0-9]', '', base)[-20:]}-{''.join(random.SystemRandom().choices(string.ascii_lowercase + string.digits, k=4))}"
        try:
            # When this process is killed the machine switches itself off, and the next tests delete it.
            made = host.run("test-machine", "make", image, name, "--owner", str(os.getpid()), "--base", base, *(["--saved"] if saved else []))
            at = [str(host.viy), "test-machine", "far-runner", name] if host.mac else made["socket"]
            began = _place(name, network, saved, host)
            runner = Connection(at, name, "steps")
            guest = runner.call("vm.state").result.get("guest", {})
            told = OSVersion.parse((guest.get("session") or {}).get("os") or (guest.get("root") or {}).get("os"))
            if told is None:
                raise VMTestError(f"The guest tools of {name} did not tell the version of macOS.")
            vm = VM(name, base, told, runner, network=network)
            vm._wait_for_address()
            # What was installed just before the shutdown is on the disk, but macOS had no time to write down that it knows it.
            # A saved desktop has that behind it.
            if image != base and not saved:
                vm._register("/Applications")
            vm._mark()
            say(f"{name} (macOS {told}) {'went on from a saved desktop' if saved else 'is ready'} after {time.monotonic() - began:.1f} s")
            vm._remember_programs()
            return cls(host, vm, lock, at)
        except BaseException:
            try:
                host.run("test-machine", "remove", name)
            except ViyError as e:
                if e.code != "vm_not_found":
                    say(f"{name} was not deleted: {e}")
            raise

    def tidy(self, between: Optional[Steps]) -> None:
        """Between two tests: ends what the last one opened and takes its rules for the network and its conditions away. Files and settings stay."""
        self.lock.touch()
        opened = {pid for pid, _ in programs(self.vm)} - self.vm._first
        if opened:
            # Asking them to quit would bring questions about unsaved documents.
            self.vm._exec(command=["/bin/kill", "-9", *map(str, sorted(opened))])
            self.vm._poll(10, lambda: None if any(pid in opened for pid, _ in programs(self.vm)) else True)
        if self.vm._has_network:
            self.vm._call("vm.net_set", {"reset": True})
        _conditions.back(self.vm)
        if between:
            between(self.vm)
        self.vm._mark()

    def answers(self) -> bool:
        """Whether the next test can use it."""
        try:
            s = self.vm._state(10)
        except ViyError:
            return False
        return s.ready and bool(s.guest.get("session")) and bool(s.guest.get("root")) and s.windows is not None and not s.person_in_control

    def remove(self) -> None:
        try:
            self.host.run("test-machine", "remove", self.vm.name)
        except ViyError as e:
            say(f"{self.vm.name} was not deleted: {e}")

    def keep(self) -> None:
        """Saves its state and leaves it to the person: ``viy start`` goes on where the test failed."""
        self.host.run("test-machine", "keep", self.vm.name)


@contextmanager
def _removed_on_error(machine: Machine) -> Iterator[None]:
    try:
        yield
    except BaseException:
        machine.remove()
        raise


def _place(name: str, network: bool, saved: bool, host: Host) -> float:
    """Starts it, and waits while macOS has no place for another VM. Answers when the start that worked began."""
    end, told = time.monotonic() + host.patience, False
    while True:
        began = time.monotonic()
        try:
            host.run(*(["test-machine", "go-on", name] if saved else ["start", name, "--wait"]), *(["--net"] if network else []))
            return began
        except ViyError as e:
            if e.code != "vm_limit":
                raise
            others = ", ".join(n for n in host.run("test-machine", "look")["running"] if n != name)
            if time.monotonic() >= end:
                raise VMTestError(f"No place became free in {seconds(host.patience)}: macOS allows two VMs at a time, and {others} are running. Stop one: viy stop …. VIY_TEST_WAIT sets how long to wait.", e)
            if not told:
                told = True
                say(f"waiting for a free place: {others} are running")
            time.sleep(2)


def image_of(image: Union[str, Image]) -> Image:
    if isinstance(image, Image):
        return image
    if isinstance(image, str):
        return Image(image)
    raise TypeError(f"An image is a name or a viytest.Image, not {image!r}.")
