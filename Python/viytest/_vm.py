"""The machine of a test."""
from __future__ import annotations

import os
import plistlib
import time
import uuid
from pathlib import Path
from typing import Any, Callable, Dict, List, Mapping, NamedTuple, Optional, Sequence, Set, Tuple, TypeVar, Union

from . import _system, _update
from ._condition import Condition
from ._conditions import Conditions, Memory, language_arguments
from ._connection import Runner
from ._element import App, Container, Element, Place, app_word
from ._errors import ViyError, VMTestError, seconds, step
from ._host import Host
from ._network import Network
from ._search import Criteria
from ._text import TextMatch, is_called
from ._system import SystemChanges, SystemExpectation, SystemMark
from ._tree import labelled
from ._types import AppInfo, ElementInfo, OSVersion, Ran, Rect, WindowInfo, connection_line, event_line, lookup_line
from ._update import AppUpdate, Sparkle
from ._versions import AppVersion

__tracebackhide__ = True

T = TypeVar("T")
PathLike = Union[str, "os.PathLike[str]"]

#: What only a person can allow, as System Settings calls it.
PERMISSIONS = {"full_disk_access": "Full Disk Access", "accessibility": "Accessibility", "system_extension": "System extension", "network_filter": "Network filter"}
#: Versions of macOS whose System Settings are known.
PERMISSION_SYSTEMS = (13, 14, 15, 26, 27)
#: Seconds to wait for the answer about a permission.
_PERMISSION_PATIENCE = 330.0
_REGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"


class State(NamedTuple):
    ready: bool
    display: Rect
    active_app: Optional[AppInfo]
    #: Applications with a Dock icon; None when they could not be read.
    apps: Optional[List[AppInfo]]
    #: With every window, covered ones too, front to back.
    windows: Optional[List[WindowInfo]]
    person_in_control: bool
    guest: Mapping[str, Any]
    unavailable: Mapping[str, str]
    #: Seconds since the last new picture of the screen, when it stands still although macOS there goes on.
    frozen: Optional[float] = None

    @classmethod
    def decode(cls, d: Any) -> "State":
        display = Rect.decode(d["display"])
        assert display is not None
        apps, windows, active = d.get("apps"), d.get("windows"), d.get("activeApp")
        return cls(d["state"] == "guest_ready", display, AppInfo.decode(active) if active else None, None if apps is None else [AppInfo.decode(a) for a in apps],
                   None if windows is None else [WindowInfo.decode(w) for w in windows], bool(d.get("personInControl")), d.get("guest", {}), d.get("unavailable", {}),
                   d.get("frozen"))


class Elements(NamedTuple):
    app: Optional[AppInfo]
    elements: List[ElementInfo]
    #: Why the list is incomplete; empty when it is whole.
    lacks: List[str]


def _all_elements(d: Any) -> List[ElementInfo]:
    out = labelled([ElementInfo.decode(e) for e in d["elements"]])
    for f in d.get("floating") or ():
        out += _all_elements(f)
    return out


class VM(Container):
    """The machine of a test. Its application and dialogs are in it; the test itself runs on this Mac.

    A test gets it from the fixture ``vm``. Looking for elements in it goes through every application with a window on the screen.
    """

    def __init__(self, name: str, image: str, os: OSVersion, runner: Runner, *, network: bool = False, interval: float = 0.1, grace: float = 30) -> None:
        self.name, self.image = name, image
        #: Version of macOS: ``if vm.os >= (27,): …``
        self.os = os
        self._runner, self._has_network = runner, network
        #: Seconds between two looks.
        self._interval = interval
        #: While an application does not answer it is busy, for example with a slow disk, and nothing can be known of it: up to so many seconds of that are not counted.
        self._grace = grace
        # Where the logs stood before the last action: what it caused counts even when it came before the expectation.
        self._events: Optional[str] = None
        self._network_log: Optional[str] = None
        #: Programs that ran when the desktop was ready; what comes later was opened by tests.
        self._first: Set[int] = set()
        self._condition_memory = Memory()
        #: Takes files for the report of the test; there is none while an image is prepared.
        self._attach: Optional[Callable[[str, bytes], None]] = None

    def __repr__(self) -> str:
        return f"<VM {self.name}, macOS {self.os}>"

    @property
    def _place(self) -> Place:
        return Place(self, "screen")

    @property
    def network(self) -> Network:
        """Rules for the network, and what went through it."""
        return Network(self)

    @property
    def conditions(self) -> Conditions:
        """Language, time, free space, appearance: what applications find around them."""
        return Conditions(self)

    # Applications

    def app(self, called: str) -> App:
        """An application by its name, as in the menu bar, or by its bundle identifier."""
        return App(self, called)

    def dialog(self, *, containing: str) -> Element:
        """A window of any application, also of the system, with this text somewhere in it."""
        return self._place.adding(Criteria("Window", holds=TextMatch(containing, part=True)))

    @step
    def launch(self, app: str, *, arguments: Sequence[str] = (), environment: Optional[Mapping[str, str]] = None, language: Optional[str] = None, region: Optional[str] = None, within: float = 60) -> App:
        """Opens an application, by name, bundle identifier or path in the VM, and waits until it is in front and answers.

        ``language``, such as ``uk``, and ``region``, such as ``UA``, are for this start only and change nothing else.
        One that lives in the menu bar may never come to the front: for it running is enough.
        """
        arguments = [*language_arguments(language, region), *arguments]
        # Fresh: without the windows of the last time.
        options, path = ["-F"], "/" in app
        for k, v in sorted((environment or {}).items()):
            options += ["--env", f"{k}={v}"]
        # A dot may be in a name too, as in zoom.us.
        ways = [[app]] if path else [["-b", app], ["-a", app]] if "." in app else [["-a", app]]
        self._mark()
        wrong = self._open(ways, options, list(arguments), tries=1 if path else 3)
        if wrong is not None:
            raise VMTestError(f"{app} did not open: {wrong}")
        word = app_word(app)
        # A path means this application and not one with a longer name, such as its helper.
        bundle = self._bundle_id(app) if path else None

        def is_it(a: AppInfo) -> bool:
            return a.bundle_id == bundle if bundle is not None else is_called(a.name, word) or is_called(a.bundle_id, word)

        asked: Set[int] = set()
        clock = time.monotonic()

        # Its file may be called other than itself, so what came to the front counts too.
        def look() -> Optional[AppInfo]:
            nonlocal clock
            s = self._state()
            front, there = s.active_app, next((a for a in s.apps or () if is_it(a)), None)
            if there and not (front and is_it(front)):
                # Asked once, for the answer does not change.
                if there.pid not in asked:
                    asked.add(there.pid)
                    if self._is_in_menu_bar(there):
                        return there
                # Right after the login the desktop may take the front back from an application that has just started.
                if time.monotonic() - clock > 5 and there.bundle_id:
                    clock = time.monotonic()
                    self._exec(command=["/usr/bin/open", "-b", there.bundle_id])
            if front is None or not any(a.pid == front.pid for a in s.apps or ()):
                return None
            return front if is_it(front) or (bundle is None and path and front.name.startswith(word)) else None

        found = self._poll(within, look)
        if found is None:
            try:
                front = self._state().active_app
            except ViyError:
                front = None
            raise VMTestError(f"{app} was opened, but did not come to the front in {seconds(within)}. In front: {front.name if front else 'nothing'}.")
        called = found.bundle_id or found.name

        # Its first start on a machine may keep it busy with the disk for long. An image without Accessibility can't tell.
        def answers() -> Optional[bool]:
            try:
                return None if "no_answer" in self._elements(app=called, limit=50, seconds=5).lacks else True
            except ViyError as e:
                if e.code == "timeout":
                    raise
                return True

        self._poll(within, answers)
        return App(self, called)

    def _open(self, ways: List[List[str]], options: List[str], arguments: List[str], tries: int) -> Optional[str]:
        """None when it opened, else why not."""
        wrong: List[str] = []
        # After its start macOS makes its list of applications anew, and for a moment some are not in it.
        for n in range(tries):
            if n:
                self._register("/Applications")
                time.sleep(n)
            wrong = []
            for way in ways:
                ran = self._exec(command=["/usr/bin/open", *options, *way, *(["--args", *arguments] if arguments else [])], timeout=60)
                if ran.status == 0:
                    return None
                wrong.append(ran.errors.strip())
        return " / ".join(wrong)

    def _is_in_menu_bar(self, app: AppInfo) -> bool:
        """Whether an application has no Dock icon, by what macOS calls its type."""
        r = self._exec(command=["/usr/bin/lsappinfo", "info", "-only", "ApplicationType", str(app.pid)])
        return r.status == 0 and "UIElement" in r.output

    def _bundle_id(self, path: str) -> Optional[str]:
        """Of the application at a path in the VM; None when it does not say."""
        r = self._exec(command=["/usr/bin/plutil", "-extract", "CFBundleIdentifier", "raw", "-o", "-", path + "/Contents/Info.plist"])
        return r.output.strip() or None if r.status == 0 else None

    @step
    def install(self, app: Union[PathLike, AppVersion]) -> App:
        """Puts an application of this Mac into /Applications, in place of an older one.

        An ``AppVersion`` is installed from whatever file it is in; a package with the installer of macOS, as root.
        """
        if isinstance(app, AppVersion):
            return _update.install(self, app)
        file = Path(app).expanduser().absolute()
        try:
            called = plistlib.loads((file / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"] if file.suffix == ".app" else None
        except (OSError, ValueError, KeyError, plistlib.InvalidFileException):
            called = None
        if not called:
            raise VMTestError(f"{file} is not an application. For a .zip, .dmg or .pkg give install an AppVersion of it; a test goes through the windows of an installer by itself.")
        path = f"/Applications/{file.name}"
        # What an installer has put there belongs to root, and a user can't even move that aside: Finder asks for a password then.
        _update._as_root(self, ["/bin/sh", "-c", 'u=$(stat -f %u /dev/console); [ ! -e "$0" ] || [ "$(stat -f %u "$0")" = $u ] || chown -R $u "$0"', path])
        self._copy("to_vm", file, path, True)
        self._register(path)
        return App(self, called)

    @step
    def update(self, old: AppVersion, new: Union[AppVersion, PathLike], *, by: Union[None, str, Sparkle] = None, keeping: Sequence[str] = (), within: float = 120) -> AppUpdate:
        """Updates the application from the version that is installed to another one, and tells what became of it.

        The new version is not started, except by Sparkle.

        :param by: ``"replacing"`` quits the old one and puts the new one in its place, as a person does with a disk image.
            ``"replacing_while_running"`` lets it go on running from files that are gone: Finder refuses that; updaters and scripts do it.
            ``"installer"`` installs the package as root, with nobody asked. ``viytest.Sparkle(…)`` lets the old version update itself.
            Without it a package is installed, and anything else is put in place of the old one.
        :param keeping: files and folders in the VM, such as ``~/notes.txt``, that have to be as they are now also after the update.
        """
        return _update.update(self, old, new if isinstance(new, AppVersion) else AppVersion(new), by, keeping, within)

    def _register(self, path: str) -> None:
        """Tells macOS that there are applications, so that they are found by their identifier."""
        r = self._exec(command=[_REGISTER, "-f", "-R", path])
        if r.status:
            raise VMTestError(f"macOS in the VM did not accept {path}: {r.errors[:300]}")

    # Permissions

    @step
    def grant(self, permission: str, app: str) -> None:
        """Gives the application with this bundle identifier a permission, the way a person does in this version of macOS.

        ``permission`` is ``"full_disk_access"``, ``"accessibility"``, ``"system_extension"`` or ``"network_filter"``. It goes with the password of the VM's
        user, ``macos`` in the credentials. An application that runs already may get it only at its next start.

        On macOS 27 ``accessibility`` is "System & App Protection Override". The application has to ask for ``system_extension`` before, and the
        extension of ``network_filter`` has to run.
        """
        self._permission(permission, app, True)

    @step
    def revoke(self, permission: str, app: str) -> None:
        """Takes it away. An application that runs may keep it until it ends. macOS 13 and 14 can't take ``system_extension`` back."""
        self._permission(permission, app, False)

    def _permission(self, permission: str, app: str, on: bool) -> None:
        if permission not in PERMISSIONS:
            raise ValueError(f"There is no permission {permission!r}. There are: {', '.join(PERMISSIONS)}.")
        if self.os.major not in PERMISSION_SYSTEMS:
            *some, last = PERMISSION_SYSTEMS
            raise VMTestError(f"viytest does not know how to {'grant' if on else 'revoke'} {PERMISSIONS[permission]} on macOS {self.os}: the way was checked only on {', '.join(map(str, some))} and {last}.")
        self._mark()
        self._call("vm.permission", {"permission": permission, "app": app, **({} if on else {"revoke": True})}, timeout=_PERMISSION_PATIENCE)

    # Mouse and keyboard

    @step
    def keys(self, *combos: str) -> None:
        """Presses keys one after another: ``"cmd+s"``, ``"return"``."""
        self._input(*({"action": "key", "keys": c} for c in combos))

    @step
    def type(self, text: str) -> None:
        """Types where the focus is. Only what the keyboard layout that is active in the VM has; for the rest there are ``paste`` and ``set``
        of an element. macOS may correct it: see ``VMCondition.text_corrections``."""
        self._input({"action": "type", "text": text})

    @step
    def paste(self, text: str) -> None:
        """Pastes with Cmd+V where the focus is. Any language, and long texts at once."""
        self._input({"action": "paste", "text": text})

    @step
    def click(self, x: float, y: float) -> None:
        """A click at a place of the screen, for what Accessibility does not show."""
        self._input({"action": "click", "x": x, "y": y, "button": "left", "count": 1})

    @step
    def choose_file(self, path: str, *, within: float = 10) -> None:
        """Gives the open or save panel on the screen a file by its whole path in the VM, which may start with ``~/``, and confirms.

        In a save panel the file gets this name in this folder. Waits for the panel, and until it has closed.
        """
        self._input({"action": "choose_file", "path": path, "ms": int(within * 1000)})

    @step
    def type_credential(self, account: str, field: str, *, submit: bool = False) -> None:
        """Types a value of the Keychain where the focus is, without telling it to the test.

        ``account`` is one of ``viy credentials``; ``macos`` is the user of the VM. ``field`` is ``"username"``, ``"email"``, ``"password"`` or a name of
        your own.
        """
        self._type_credential(account, field, None, submit)

    def _type_credential(self, account: str, field: str, ref: Optional[str], submit: bool) -> None:
        self._mark()
        r = self._call("vm.type_credential", {"account": account, "field": field, "submit": submit, **({} if ref is None else {"ref": ref})}, timeout=120)
        if r["outcome"] != "typed":
            raise VMTestError(f'Typing {field} of "{account}" was interrupted: the focus went elsewhere.')

    def _input(self, *actions: Mapping[str, Any]) -> None:
        self._mark()
        self._call("vm.input", {"actions": list(actions)}, timeout=120)

    # Files and commands

    @step
    def run(self, command: Union[str, Sequence[str]], *, as_root: bool = False, timeout: float = 30) -> Ran:
        """Runs a line of the shell as the user of the VM, or as root; a list is a program with its arguments as they are, without the shell.

        A code other than 0 is no error here: look at ``status``.
        """
        self._mark()
        what: Dict[str, Any] = {"shell": command} if isinstance(command, str) else {"command": [str(c) for c in command]}
        return self._exec(**what, as_root=as_root, timeout=timeout)

    def _exec(self, *, as_root: bool = False, timeout: float = 30, **what: Any) -> Ran:
        method, more = ("vm.exec_root", {"root": True}) if as_root else ("vm.exec", {})
        return Ran.decode(self._call(method, {**what, "timeout": timeout, **more}, timeout=timeout + 20))

    @step
    def copy_to_vm(self, file: PathLike, path: str, *, replace: bool = False) -> None:
        """Copies a file or a folder of this Mac into the VM."""
        self._copy("to_vm", file, path, replace)

    @step
    def copy_from_vm(self, path: str, file: PathLike, *, replace: bool = False) -> None:
        """Copies a file or a folder of the VM to this Mac."""
        self._copy("from_vm", file, path, replace)

    def _copy(self, way: str, file: PathLike, path: str, replace: bool) -> None:
        self._call("vm.copy", {"direction": way, "hostPath": str(Path(file).expanduser().absolute()), "vmPath": path, "replace": replace}, timeout=600)

    @step
    def screenshot(self, name: str, *, of: Optional[Element] = None) -> bytes:
        """A PNG picture of the screen, or of an element or window. It also goes into the report of the test under this name."""
        frame = None if of is None else of._find(10).info.frame
        png = self._runner.call("vm.screenshot", {} if frame is None else {"region": frame.json}, 30).data
        if png is None:
            raise VMTestError("No screenshot came.")
        if self._attach:
            self._attach(name if name.endswith(".png") else name + ".png", png)
        return png

    # Expecting

    @step
    def expect(self, condition: Condition, *, within: float = 10) -> None:
        """Waits until it is so; when it does not become so in time, the test ends here."""
        r = self._wait(condition, within)
        if r["satisfied"]:
            return
        out, state = f"Waited {seconds(within)} in vain for: {condition.words}.", r.get("state") or {}
        if condition.wait["kind"] == "window" and state.get("windows") is not None:
            # Panels lie above the ordinary windows, but below the menu bar.
            there = [w for w in map(WindowInfo.decode, state["windows"]) if (w.layer == 0 or _is_floating(w)) and w.on_screen is not False]
            out += "\nOpen windows: " + (", ".join(f'{w.app.name} "{w.title or ""}"' + (f" #{w.identifier}" if w.identifier is not None else "") for w in there[:10]) or "none")
        if condition.wait["kind"] == "app" and state.get("apps") is not None:
            out += f"\nRunning: {', '.join(a['name'] for a in state['apps'])}"
        raise VMTestError(out)

    @step
    def expect_run(self, line: str, *, status: int = 0, output: Optional[str] = None, within: float = 10) -> None:
        """Runs a line of the shell until it ends with this code and has ``output`` in what it writes: for files, settings and everything else that
        the screen does not show. It may run many times, so it should only look: ``vm.expect_run("cat ~/note.txt", output="Hello")``."""
        last: Optional[Ran] = None

        def look() -> Optional[bool]:
            nonlocal last
            last = self._exec(shell=line, timeout=max(10, within))
            return True if last.status == status and not last.timed_out and (output is None or output in last.output) else None

        if self._poll(within, look):
            return

        def beginning(s: str) -> str:
            t = s.strip()
            return t[:500] + "…" if len(t) > 500 else t

        out = f"Waited {seconds(within)} in vain for: {line}" + (f" to end with {status}" if output is None else f' to write "{output}"') + "."
        if last and last.timed_out:
            out += "\nIt did not end."
        elif last:
            said, errors = beginning(last.output), beginning(last.errors)
            out += f"\nIt ended with {last.status}" + (f" and wrote: {said}" if said else " and wrote nothing.") + (f"\nErrors: {errors}" if errors else "")
        raise VMTestError(out)

    @step
    def never(self, condition: Condition, *, during: float) -> None:
        """Watches for ``during`` seconds, and ends the test as soon as it becomes so."""
        r = self._wait(condition, during)
        if not r["satisfied"]:
            return
        seen = _found(r["found"][0]) if r.get("found") else ""
        raise VMTestError(f"Should not have happened in {seconds(during)}, but did: {condition.words}." + (f"\n{seen}" if seen else ""))

    def _wait(self, c: Condition, time_: float) -> Any:
        end = time.monotonic() + time_
        while True:
            left = max(0.0, end - time.monotonic())
            part = min(60.0, left)
            since = {k: v for k, v in (("since", self._events), ("networkSince", self._network_log)) if v is not None}
            r = self._call("vm.wait_for", {"conditions": [c.wait], "timeout": part, **since}, timeout=part + 30)
            if r["satisfied"] or left <= 60:
                return r

    # The system

    @step
    def mark_system(self) -> SystemMark:
        """Remembers how the system is now: files where software puts itself, services, extensions, permissions and the rest. Takes a few seconds."""
        return _system.mark(self, f"test-{uuid.uuid4().hex[:8]}")

    @step
    def system_changes(self, since: SystemMark) -> SystemChanges:
        """Everything that is different since then, each file by itself."""
        return _system.changes(_system.read(self, since))

    @step
    def expect_system(self, *wanted: SystemExpectation, since: SystemMark, nothing_else: bool = False, allowing: Sequence[SystemExpectation] = (), unknown: Sequence[str] = ("permissions",), within: float = 30) -> None:
        """Waits until all of this has changed since the mark; when it has not in time, the test ends here.

        :param nothing_else: other changes are wrong too, except those of ``allowing``.
        :param unknown: areas that may be unknown. What is unknown otherwise ends the test, for nobody can say that nothing changed there.
        """
        if allowing and not nothing_else:
            raise ValueError("allowing goes with nothing_else=True: without it other changes don't matter.")
        _system.settle(self, since, "What changed in the system is not what was expected", wanted, allowing if nothing_else else None, unknown, within)

    @step
    def expect_nothing_left(self, *, since: SystemMark, allowing: Sequence[SystemExpectation] = (), unknown: Sequence[str] = ("permissions",), within: float = 30) -> None:
        """After a removal: waits until the system is as it was at the mark, except ``allowing``."""
        _system.settle(self, since, "The system is not as it was", (), allowing, unknown, within)

    # Inside

    def _ask(self, question: str, **about: Any) -> Any:
        """``viy`` on this Mac knows it."""
        return Host.here().ask(question, **about)

    def _remember_programs(self) -> None:
        self._first = {pid for pid, _ in programs(self)}

    def _wait_for_address(self) -> None:
        """The network of a VM comes some seconds after its desktop. Asked only when tests control it."""
        if self._has_network and not self._poll(60, lambda: True if self._exec(command=["/usr/sbin/ipconfig", "getifaddr", "en0"]).status == 0 else None):
            raise VMTestError(f"{self.name} got no network address in a minute.")

    def _call(self, method: str, params: Optional[Dict[str, Any]] = None, timeout: float = 30) -> Any:
        return self._runner.call(method, params, timeout).result

    def _state(self, timeout: float = 15) -> State:
        return State.decode(self._call("vm.state", {"all": True}, timeout))

    def _elements(self, **request: Any) -> Elements:
        d = self._call("vm.elements", request, 60)
        return Elements(AppInfo.decode(d["app"]) if d.get("app") else None, _all_elements(d), [*d.get("truncated", ()), *(["no_answer"] if d.get("unresponsive") else ())])

    def _mark(self) -> None:
        """Remembers where the logs stand; called before everything that changes something in the VM."""
        self._events = self._cursor("vm.events") or self._events
        if self._has_network:
            self._network_log = self._cursor("vm.net_log") or self._network_log

    def _cursor(self, log: str) -> Optional[str]:
        try:
            cursor: str = self._call(log, {"limit": 1})["cursor"]
            return cursor
        except ViyError:
            return None

    def _poll(self, within: float, look: Callable[[], Optional[T]], unsure: Callable[[], bool] = lambda: False) -> Optional[T]:
        """Looks until there is an answer or the time is out. What fails only for a moment is asked again."""
        end, left = time.monotonic() + within, self._grace
        while True:
            last: Optional[Exception] = None
            began, silent = time.monotonic(), False
            try:
                t = look()
                if t is not None:
                    return t
            except (ViyError, VMTestError) as e:
                cause = e if isinstance(e, ViyError) else e.cause
                if cause is None or cause.code not in ("stale_ref", "timeout", "guest_not_connected", "window_not_found"):
                    raise
                last, silent = e, cause.code == "timeout"
            time.sleep(self._interval)
            # An answer takes about 50 ms; one that took seconds has used up the time just as silence does.
            took = time.monotonic() - began
            d = min(left, took if silent or unsure() else max(0.0, took - 0.2))
            end, left = end + d, left - d
            if time.monotonic() >= end:
                if last:
                    raise last
                return None


def programs(vm: VM) -> List[Tuple[int, str]]:
    """Applications of the user, also those without a Dock icon; not what macOS itself starts."""
    out = []
    for line in vm._exec(command=["/bin/ps", "-axo", "pid=,comm="]).output.splitlines():
        pid, _, path = line.strip().partition(" ")
        path = path.strip()
        if pid.isdigit() and ".app/Contents/MacOS/" in path and ".appex/" not in path and path.startswith(("/Applications/", "/System/Applications/", "/Users/")):
            out.append((int(pid), path))
    return out


def _is_floating(w: WindowInfo) -> bool:
    menu_bar_item = 24 <= w.layer <= 25 and w.frame.y <= 1 and w.frame.height <= 50
    return w.layer > 0 and not w.overlay and not menu_bar_item and w.app.bundle_id != "com.apple.dock"


def _found(d: Mapping[str, Any]) -> str:
    if d.get("event"):
        return event_line(d["event"])
    if d.get("window"):
        return WindowInfo.decode(d["window"]).line
    if d.get("connection"):
        return connection_line(d["connection"])
    if d.get("lookup"):
        return lookup_line(d["lookup"])
    return d.get("text") or (d["app"]["name"] if d.get("app") else "")
