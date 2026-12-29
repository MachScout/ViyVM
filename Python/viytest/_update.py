"""Installing a version of an application, and updating it to another one."""
from __future__ import annotations

import fnmatch
import os
import random
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Any, Callable, List, Optional, Sequence, Union

from ._element import App
from ._errors import VMTestError, seconds, step
from ._host import Host
from ._search import Criteria
from ._text import TextMatch, is_called
from ._types import Ran
from ._versions import AppVersion

if TYPE_CHECKING:
    from ._vm import VM

__tracebackhide__ = True

WAYS = ("replacing", "replacing_while_running", "installer")
_QUIT = """ObjC.import("AppKit");
function run(a) { const l = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(a[0]); for (let i = 0; i < l.count; i++) l.objectAtIndex(i).terminate; }"""


@dataclass(frozen=True)
class Sparkle:
    """The old version updates itself with Sparkle, from a feed in the VM that offers the new one. For ``vm.update(…, by=…)``.

    ``signature`` is ``sparkle:edSignature`` of the archive, as ``sign_update`` prints it. ``steps`` is a function that does with the application
    what a person does: choose the menu item, and press the buttons until it restarts. The application is started with the address of the feed,
    and with ``arguments``.
    """

    signature: str
    steps: Callable[[App], object]
    arguments: Sequence[str] = ()


@dataclass(frozen=True)
class DataChange:
    """A setting or a file that is not as it was."""

    #: ``"added"``, ``"changed"`` or ``"gone"``.
    kind: str
    #: ``"setting"`` or ``"file"``.
    what: str
    #: Key of the setting, or path in the VM.
    name: str
    _words: str

    def __str__(self) -> str:
        return self._words


class AppUpdate:
    """An update that was made: what is there now, and what can be asked about it later, when the new version has run."""

    def __init__(self, vm: "VM", old: AppVersion, new: AppVersion, path: str, there: Any, before: str, data: Any, keeping: Sequence[str]) -> None:
        self.app = App(vm, new.id)
        self.old, self.new = old, new
        #: Where the new version is in the VM.
        self.path = path
        #: As they are in the VM now.
        self.version: str = there["version"]
        self.build: str = there["build"]
        #: Why permissions given to the old version, and what it keeps in the Keychain, are not for the new one; None when they stay.
        #: It follows from the signatures; the permissions of the VM are not looked at.
        self.permissions_lost: Optional[str] = vm._ask("permissionsLost", old=old._json, new=new._json)
        #: ``_data``: as it was before the update, or why it could not be read.
        self._vm, self._before, self._data, self._keeping = vm, before, data, keeping

    @property
    def keeps_permissions(self) -> bool:
        return self.permissions_lost is None

    def __str__(self) -> str:
        return f"{self.old} → {self.new}" + (", permissions stay" if self.permissions_lost is None else f", permissions are lost: {self.permissions_lost}")

    def __repr__(self) -> str:
        return f"<AppUpdate {self}>"

    @step
    def changes(self) -> List[DataChange]:
        """Settings that are new, changed or gone since the moment before the update, and so with the files of ``keeping``; of the files in
        Application Support those that are new or gone. The names of settings are told, never their values.

        What macOS and Sparkle write there by themselves is left out. An application may write its settings some seconds after its start.
        """
        if isinstance(self._data, VMTestError):
            raise VMTestError(str(self._data))
        now = _data(self._vm, self.new, self._keeping, self.old)
        return [DataChange(c["kind"], c["what"], c["name"], c["words"]) for c in self._vm._ask("dataChanges", before=self._data, now=now)]

    @step
    def expect_data_kept(self, *, allowing: Sequence[str] = ()) -> None:
        """Ends the test when a setting or a file is gone, or a setting or a file of ``keeping`` has changed. New ones are no loss.

        ``allowing`` has names of settings and paths of files that may; ``*`` stands for anything.
        """
        lost = [c for c in self.changes() if c.kind != "added" and not any(fnmatch.fnmatchcase(c.name, a) for a in _list(allowing, "allowing"))]
        if lost:
            raise VMTestError(f"{self.old} → {self.new} did not keep everything:\n" + "\n".join(f"- {c}" for c in lost[:30]) + (f"\nand {len(lost) - 30} more" if len(lost) > 30 else ""))

    @step
    def old_parts(self) -> List[str]:
        """What is still of the old version: its processes, helpers in /Library/PrivilegedHelperTools, active system extensions, launch daemons
        and agents whose program is gone, and the application itself when the new one has another name."""
        return self._old_parts()

    def _old_parts(self) -> List[str]:
        now = look(self._vm, *{self.old.path, self.path})
        out: List[str] = self._vm._ask("oldParts", old=self.old._json, new=self.new._json, path=self.path, before=self._before, now=now)
        return out

    @step
    def expect_nothing_old(self, *, within: float = 30) -> None:
        """Waits until nothing of the old version is left: helpers and extensions change only after the new one has started."""
        left: List[str] = []

        def gone() -> Optional[bool]:
            nonlocal left
            left = self._old_parts()
            return None if left else True

        if not self._vm._poll(within, gone):
            raise VMTestError(f"{self.old} → {self.new} left something of the old version after {seconds(within)}:\n" + "\n".join(f"- {p}" for p in left))


def _list(texts: Sequence[str], name: str) -> List[str]:
    if isinstance(texts, str):
        # Its letters would be taken for the list.
        raise TypeError(f"{name} is a list: {name}=[{texts!r}].")
    return list(texts)


def install(vm: "VM", v: AppVersion) -> App:
    _put(vm, v)
    _confirm(vm, v, v.path)
    return App(vm, v.id)


def update(vm: "VM", old: AppVersion, new: AppVersion, by: Union[None, str, Sparkle], keeping: Sequence[str], within: float) -> AppUpdate:
    way = by if by is not None else "installer" if new.installer else "replacing"
    # What can be known without the VM is told before anything is changed in it.
    if isinstance(way, Sparkle):
        vm._ask("sparkleCheck", old=old._json, new=new._json, signature=way.signature)
    elif way not in WAYS:
        raise ValueError(f"by is one of {', '.join(WAYS)}, or a viytest.Sparkle(…), not {way!r}.")
    elif way == "installer" and not new.installer:
        raise VMTestError(f'{new.file} has no installer package. Update by "replacing", or give the .pkg.')
    elif way != "installer" and new.installer:
        raise VMTestError(f'{new.file} is an installer package: update by "installer".')
    keeping = _list(keeping, "keeping")
    _confirm(vm, old, old.path, " Install it first: vm.install(old).")
    if way not in ("installer", "replacing_while_running"):
        _quit(vm, old)
    data: Any
    try:
        data = _data(vm, old, keeping)
    except VMTestError as e:
        # macOS 27 lets nobody into the sandbox of an application, and not every test asks for its data. Whoever does is told then.
        if keeping:
            raise
        data = e

    before, path = look(vm, old.path), new.path
    if isinstance(way, Sparkle):
        path, before = old.path, _update_itself(vm, old, new, way, within)
    else:
        _put(vm, new)
    return AppUpdate(vm, old, new, path, _confirm(vm, new, path), before, data, keeping)


def _put(vm: "VM", v: AppVersion) -> None:
    if not v.installer:
        vm.install(v.app)
        return
    there = f"/private/tmp/viy-{os.urandom(4).hex()}.pkg"
    vm._copy("to_vm", v.installer, there, False)
    # Older packages may have a certificate that has ended since.
    r = _as_root(vm, ["/usr/sbin/installer", "-allowUntrusted", "-pkg", there, "-target", "/"], 600)
    _as_root(vm, ["/bin/rm", "-rf", there])
    if r.status:
        said = "\n".join([l for l in (r.output + r.errors).split("\n") if l][-5:])
        raise VMTestError(f"{v.installer.name} was not installed: " + ("it did not end in 10 minutes." if r.timed_out else f"installer ended with {r.status}.") + (f"\n{said}" if said else ""))
    vm._register("/Applications")


def _confirm(vm: "VM", v: AppVersion, path: str, advice: str = "") -> Any:
    """That exactly this version is at the path. Two builds may have the same version, so the signature is compared too."""
    there = vm._ask("installed", version=v._json, path=path, look=look(vm, path))
    package = not advice and v.installer
    if there is None:
        raise VMTestError(f"There is no {path} in the VM." + (" An installer may leave out an application that is there already in another place." if package else advice))
    if there.get("wrong"):
        raise VMTestError(f"{path} is {there['wrong']}, and not {v} of {v.file.name}." + (" The installer reported success; packages leave out what is older than the installed application." if package else advice))
    return there


def _as_root(vm: "VM", command: Sequence[str], timeout: float = 60) -> Ran:
    return vm._exec(command=list(command), as_root=True, timeout=timeout)


def look(vm: "VM", *paths: str) -> str:
    """What is installed there, what runs, and what software has put into the system."""
    r = _as_root(vm, [*Host.here().look_command, *paths])
    if r.status or r.truncated:
        raise VMTestError(f"What is installed in the VM could not be read: {'no answer in a minute' if r.timed_out else r.errors[:300]}")
    return r.output


def _quit(vm: "VM", v: AppVersion) -> None:
    """As a person does it, so that the application can save what it wants to."""
    program = v.path + "/Contents/MacOS/"

    def runs() -> bool:
        return any(l.startswith(program) for l in vm._exec(command=["/bin/ps", "-axo", "comm="]).output.split("\n"))

    if not runs():
        return
    front = vm._state().active_app
    if front and is_called(front.bundle_id, v.id):
        vm._input({"action": "key", "keys": "cmd+q"})
    else:
        # One of the menu bar is seldom in front. macOS asks nobody whether this is allowed: seen with LuLu on 15.6.1.
        vm._exec(command=["/usr/bin/osascript", "-l", "JavaScript", "-e", _QUIT, v.id])
    if not vm._poll(20, lambda: None if runs() else True):
        raise VMTestError(f'{v} did not quit in 20 s. Maybe it asks something: whether to quit at all, or about a document that is not saved. Quit it in the test before the update, end it with kill(), or update it while it runs: by="replacing_while_running".')


def _data(vm: "VM", v: AppVersion, keeping: Sequence[str], again: Optional[AppVersion] = None) -> Any:
    """Settings and files of the application. ``again`` is the old version when the state after the update is read: a folder may still have its old name."""
    commands = vm._ask("commands", versions=[v._json, *([again._json] if again else [])], keeping=list(keeping))
    r = _allowed(vm, commands["settings"], 30)
    settings = r.output if r.status == 0 and not r.truncated else None

    def files(command: List[str]) -> str:
        paths, f = ", ".join(command[5:]), _allowed(vm, command, 60)
        if f.timed_out:
            raise VMTestError(f"The files {paths} could not be read in 60 s.")
        if f.status or f.errors or f.truncated:
            raise VMTestError(f"The files {paths} could not be read: {'there are too many' if f.truncated else f.errors[:300]}")
        return f.output

    a = None
    # macOS 13 to 15 may say so instead of giving an empty list.
    if settings is not None or "does not exist" in r.errors:
        a = vm._ask("data", settings=settings, names=files(commands["names"]), contents=files(commands["contents"]) if keeping else "", keeping=list(keeping))
    if a is None or a.get("data") is None:
        raise VMTestError(f"The settings of {v.id} could not be read: {'no answer in 30 s' if r.timed_out else 'they are longer than 1 MB' if r.truncated else r.errors[:300]}")
    if again is None and a["missing"]:
        raise VMTestError(f"keeping: there is no {', '.join(a['missing'])} in the VM before the update.")
    return a["data"]


def _allowed(vm: "VM", command: List[str], timeout: float) -> Ran:
    """macOS asks on the screen whether the guest tools may read what is in Desktop, Documents and Downloads, and since macOS 14 what belongs to an
    application in a sandbox; until then the command waits. That is about ViyVM and not about the application under test, so the answer is given
    here, and the command once more."""
    # Up to guest tools of 0.1.0 a question is told only when this is over. Newer ones tell it sooner, but need up to 11 s to be sure of it.
    limit = min(15.0, timeout)
    for _ in range(5):
        r = vm._exec(command=command, timeout=limit)
        if not r.timed_out:
            return r
        # Without a question the command only takes long, and nothing on the screen is about it.
        if r.asked is None:
            if limit >= timeout:
                return r
            limit = timeout
            continue
        # Up to guest tools of 0.1.0 macOS names the daemon, later the application around it.
        name = "viy-guest-daemon" if "viy-guest-daemon" in r.asked else "ViyGuestTools"
        dialog = vm.app("com.apple.UserNotificationCenter")._place.adding(Criteria("Window", holds=TextMatch(name, part=True)))
        buttons = dialog.button()
        try:
            dialogs, there = len(dialog.all()), len(buttons.all())
        except VMTestError:
            break
        # With two of them it is not known which one is meant.
        if dialogs != 1 or there < 2:
            break
        # Its words are in the language of the VM, but in all versions the last button is the one that allows it.
        buttons[there - 1].click()
    return vm._exec(command=command, timeout=timeout)


def _update_itself(vm: "VM", old: AppVersion, new: AppVersion, way: Sparkle, within: float) -> str:
    """Gives the look at the machine while the old version ran."""
    folder = f"/private/tmp/viy-feed-{os.urandom(4).hex()}"
    try:
        port = _serve(vm, new, folder, way.signature)
        # As arguments they hold for this start only, and count more than what is in Info.plist; nothing of them stays in the settings.
        # Without the second one Sparkle would ask at the second start whether it may look for updates by itself.
        app = vm.launch(old.path, arguments=["-SUFeedURL", f"http://localhost:{port}/appcast.xml", "-SUEnableAutomaticChecks", "NO", *way.arguments])
        before = look(vm, old.path)
        way.steps(app)

        def done() -> Optional[bool]:
            there = vm._ask("installed", version=new._json, path=old.path, look=look(vm, old.path))
            return True if there and not there.get("wrong") else None

        if not vm._poll(within, done):
            asked = vm._exec(command=["/bin/cat", f"{folder}/requests.txt"]).output
            raise VMTestError(f"{old} did not update itself to {new} in {seconds(within)} after the steps. {vm._ask('sparkleSaid', requests=asked)}")
        return before
    finally:
        try:
            vm._exec(command=["/bin/sh", "-c", f"/usr/sbin/httpd -f {folder}/httpd.conf -k stop; rm -rf {folder}"])
        except Exception:
            # The machine may be gone; the reason why is told already.
            pass


def _serve(vm: "VM", new: AppVersion, folder: str, signature: str) -> int:
    """A web server of macOS inside the VM, with the feed and the archive."""
    vm._exec(command=["/bin/mkdir", "-p", f"{folder}/files"])
    vm._copy("to_vm", new.file, f"{folder}/files/update{new.file.suffix}", False)
    said = ""
    # A port may be taken; nobody knows which are free.
    for _ in range(3):
        port = random.randint(20000, 48000)
        texts = vm._ask("sparkleFiles", new=new._json, folder=folder, port=port, length=new.file.stat().st_size, signature=signature)
        with tempfile.TemporaryDirectory(prefix="viy-feed-") as here:
            for name, text in (("files/appcast.xml", texts["feed"]), ("httpd.conf", texts["server"])):
                file = Path(here) / Path(name).name
                file.write_text(text, encoding="utf-8")
                vm._copy("to_vm", file, f"{folder}/{name}", True)
        r = vm._exec(command=["/usr/sbin/httpd", "-f", f"{folder}/httpd.conf", "-k", "start"])
        said = r.errors + r.output
        if r.status == 0 and vm._poll(10, lambda: True if vm._exec(command=["/usr/bin/curl", "-sfo", "/dev/null", f"http://localhost:{port}/appcast.xml?ready"]).status == 0 else None):
            return port
    raise VMTestError(f"The feed for Sparkle could not be served in the VM: {said[:300] or 'the server does not answer'}")
