"""Conditions, changes of the system, updates and commands, with a made-up runner. ``viy`` answers from ``questions.json``."""
from __future__ import annotations

import plistlib
import re
from pathlib import Path
from typing import Any, Callable, Dict, List

import pytest

from made_up import MadeUpRunner, el, look, rect, win
from made_up_mac import QUESTIONS, answered
from viytest import AppVersion, Sparkle, SystemExpectation, ViyError, VMCondition, VMTestError, _conditions, _host

ASKED = {name: (ask, answer) for name, ask, answer in QUESTIONS}


class Viy:
    look_command = ["/bin/zsh", "-c", "…", "look"]

    def __init__(self) -> None:
        #: Answers that depend on files of a Mac, so the samples have none. The names are those of the questions.
        self.own: Dict[str, Callable[..., Any]] = {}

    def ask(self, question: str, **about: Any) -> Any:
        return self.own[question](**about) if question in self.own else answered({question: about})


@pytest.fixture(autouse=True)
def viy(monkeypatch: pytest.MonkeyPatch) -> Viy:
    v = Viy()
    monkeypatch.setattr(_host.Host, "here", classmethod(lambda cls: v))
    return v


def message(do: Callable[[], object]) -> str:
    with pytest.raises(VMTestError) as e:
        do()
    return str(e.value)


# Conditions


class Desk(MadeUpRunner):
    """Remembers the changes and answers each with the next result."""

    def __init__(self, *answers: Dict[str, Any]) -> None:
        super().__init__()
        left = list(answers)

        def answer(method: str, params: Any) -> Any:
            if method == "vm.conditions_set":
                return {"steps": [], "state": {}, **(left.pop(0) if left else {})}
            if method == "vm.exec":
                return {"status": 0, "output": "  77 /Applications/A.app/Contents/MacOS/A\n  78 /usr/libexec/b\n", "errors": ""}
            return None

        self.answer = answer

    @property
    def changes(self) -> List[Any]:
        return self.of("vm.conditions_set")


def test_only_what_a_test_changed_goes_back() -> None:
    d = Desk()
    vm = d.vm()
    _conditions.apply([VMCondition.appearance("dark")], vm)
    _conditions.back(vm)
    assert d.changes == [{"appearance": "dark"}]
    vm.conditions.set(VMCondition.free_space(500))
    _conditions.back(vm)
    _conditions.back(vm)
    assert d.changes[1:] == [{"freeSpace": 500_000_000}, {"reset": True, "appearance": "dark"}]
    _conditions.apply([], vm)
    assert len(d.changes) == 3


def test_a_time_begins_anew_for_every_test() -> None:
    d = Desk()
    vm = d.vm()
    _conditions.apply([VMCondition.time("2027-03-28 01:59:50"), VMCondition.appearance("dark")], vm)
    _conditions.back(vm)
    assert d.changes[-1] == {"time": "2027-03-28 01:59:50"}
    vm.conditions.set(VMCondition.time("+1d"))
    vm.conditions.reset()
    assert d.changes[-1] == {"reset": True, "time": "2027-03-28 01:59:50", "appearance": "dark"}


def test_a_restart_is_taken_back_with_a_restart() -> None:
    d = Desk({"restarted": True})
    vm = d.vm()
    vm.conditions.set(VMCondition.language("uk", everywhere=True))
    # What runs after the restart was not opened by a test.
    assert vm._first == {77}
    _conditions.back(vm)
    assert d.changes == [{"language": "uk", "restart": True}, {"reset": True, "restart": True}]


def test_a_condition_that_did_not_work_is_told() -> None:
    d = Desk({"steps": [{"name": "appearance", "outcome": "set", "value": "dark"}, {"name": "moreContrast", "outcome": "failed", "problem": "this macOS lets only System Settings change it"}]})
    vm = d.vm(os=(15, 6))
    assert message(lambda: vm.conditions.set(VMCondition.appearance("dark"), VMCondition.more_contrast())) == "macOS 15.6 did not take every condition. more contrast: FAILED, this macOS lets only System Settings change it"
    # The one that worked still has to go back.
    _conditions.back(vm)
    assert d.changes[-1]["reset"]

    def old(method: str, params: Any) -> Any:
        if method == "vm.conditions_set":
            raise ViyError("tools_outdated", "The guest tools of this VM (0.1.0) don't know conditions.", "Update them: viy tools update <vm>")

    d.answer = old
    assert "don't know conditions. (Update them: viy tools update <vm>)" in message(lambda: vm.conditions.set(VMCondition.less_motion()))


def test_the_state_of_conditions() -> None:
    r = MadeUpRunner()
    r.answer = lambda method, params: {"state": {"timeZone": "Europe/Kyiv", "freeSpace": 5, "moreContrast": False, "changed": ["timeZone"], "unknown": {"textSize": "no such setting"}, "newer": 1}} if method == "vm.conditions" else None
    s = r.vm().conditions.current()
    assert (s.time_zone, s.free_space, s.more_contrast, s.appearance, s.changed, s.unknown) == ("Europe/Kyiv", 5, False, None, ("time_zone",), {"text_size": "no such setting"})


# The system


def changing(*answers: Any) -> MadeUpRunner:
    """Gives one answer after the other; the last one again and again."""
    r, left = MadeUpRunner(), list(answers)

    def answer(method: str, params: Any) -> Any:
        if method == "vm.system_mark":
            return {"mark": {"name": params["name"], "date": 0, "files": 1, "seconds": 1}, "unknown": [{"area": "rights", "why": "closed"}, {"area": "rights", "why": "locked"}], "dropped": []}
        if method == "vm.system_changes":
            return {**(left.pop(0) if len(left) > 1 else left[0])}
        return None

    r.answer = answer
    return r


def sample(name: str) -> Any:
    return ASKED[name][0]["systemProblems"]["changes"]


APP, DAEMON = SystemExpectation.added("files", "/Applications/X.app"), SystemExpectation.added("daemons", "com.example.*")


def test_it_waits_until_the_installer_is_ready() -> None:
    r = changing(sample("not all of it"), sample("all that was wanted"))
    mark = r.vm().mark_system()
    assert mark.name.startswith("test-") and mark.unknown == {"rights": "closed; locked"}
    r.vm().expect_system(APP, DAEMON, since=mark, nothing_else=True, within=5)
    assert r.of("vm.system_changes") == [{"mark": mark.name, "all": True}] * 2


def test_what_is_left_is_told() -> None:
    r = changing(sample("something is left"))
    mark = r.vm().mark_system()
    text = message(lambda: r.vm().expect_nothing_left(since=mark, within=0))
    assert text.startswith("The system is not as it was after 0 s.\n") and "+ /Library/Logs/X" in text
    changing(sample("what may be left")).vm().expect_nothing_left(since=mark, allowing=[SystemExpectation.any("files", "/Library/Logs/*")], within=0)


def test_remarks_come_with_the_failure(viy: Viy) -> None:
    viy.own["systemProblems"] = lambda **about: ["Nobody expected"]
    r = changing({**sample("something is left"), "remarks": ["The VM was started anew."]})
    assert message(lambda: r.vm().expect_system(since=r.vm().mark_system(), within=0)) == "What changed in the system is not what was expected after 0 s.\nNobody expected\nNote: The VM was started anew."


def test_changes_come_in_parts() -> None:
    whole = sample("all that was wanted")
    first, second = whole["changes"]
    r = changing({**whole, "changes": [first], "next": "n1"}, {**whole, "changes": [second]})
    mark = r.vm().mark_system()
    c = r.vm().system_changes(mark)
    assert [x.id for x in c.changes] == ["/Applications/X.app", "com.example.x"] and [x.id for x in c["daemons"]] == ["com.example.x"] and c["ports"] == []
    assert r.of("vm.system_changes")[1] == {"next": "n1"} and str(c).splitlines()[1] == "daemons: + com.example.x: starts /x"
    with pytest.raises(ValueError, match="There is no area 'demons'"):
        c["demons"]


# Versions and updates


#: As macOS shows it to somebody who does not speak English.
QUESTION = [el(0, "Window", "alert", at=rect(510, 110, 260, 196)), el(1, "StaticText", value="„ViyGuestTools“ möchte auf Daten anderer Apps zugreifen.", at=rect(529, 213, 222, 34)),
            el(1, "Button", "Nicht erlauben", id="action-button-3", at=rect(525, 261, 112, 30)), el(1, "Button", "Erlauben", id="action-button-1", at=rect(643, 261, 112, 30))]
OLD, NEW = (AppVersion._of(ASKED[n][0]["installed"]["version"]) for n in ("the old one is there", "the new one is there"))


class Installed(MadeUpRunner):
    """A machine that knows only what is installed in it, what runs, and the settings and files of an application."""

    def __init__(self, look: str, update_works: bool = True) -> None:
        super().__init__()
        self.look, self.runs, self.data, self.quits = look, True, ASKED["data before"][0]["data"], True
        self.done: List[str] = []
        self.requests = "/appcast.xml?ready 200\n/appcast.xml 200\n"
        self.answer = self._do
        self.update_works = update_works
        #: How many times macOS asks whether the guest tools may read something; commands that read settings and files wait until then.
        self.questions = 0
        #: Whether ViyVM says that a command waits for macOS, and whose window the question is in.
        self.told, self.sure_after, self.asker = True, 0, "com.apple.UserNotificationCenter"
        #: What the command for the settings says when macOS lets nobody into the sandbox.
        self.refused = ""
        self.windows = [win("w9", "UserNotificationCenter", QUESTION[0]["frame"], "alert", 3)]

    def _do(self, method: str, params: Any) -> Any:
        ran = lambda output="", status=0: {"status": status, "output": output, "errors": ""}
        if method == "vm.state":
            self.front = {"pid": 7, "name": "Notes", "bundleID": "com.example.notes"}
            self.apps = [self.front]
        if self.questions:
            if method == "vm.elements":
                return look(*QUESTION, app={"pid": 9, "name": "UserNotificationCenter", "bundleID": self.asker}) if params.get("app", self.asker) == self.asker else look(app=None)
            if method == "vm.input":
                self.done.append("allow")
                self.questions -= 1
                return None
            if method == "vm.exec" and params["command"][3:4] in (["settings"], ["files"]):
                return {"status": 143, "output": "", "errors": "", "timedOut": True, **({"asked": QUESTION[1]["value"]} if self.told and params["timeout"] >= self.sure_after else {})}
        if method == "vm.input":
            self.done.append("quit")
            self.runs = not self.quits
        if method == "vm.copy":
            self.done.append(f"copy to {params['vmPath']}")
            if params["vmPath"] == "/Applications/Notes.app" and self.update_works:
                self.look = ASKED["the new one is there"][0]["installed"]["look"]
        if method not in ("vm.exec", "vm.exec_root"):
            return None
        c = params["command"]
        if c[3:4] == ["settings"]:
            self.done.append("settings")
            if self.refused:
                return {"status": 1, "output": "", "errors": self.refused}
            return ran(self.data["settings"])
        if c[0] == "/bin/zsh":
            # The command that looks comes without a script here, the others as ViyVM gives them.
            return ran(self.look if c[3] == "look" else self.data[c[4]])
        if c[0] == "/bin/ps":
            return ran("/Applications/Notes.app/Contents/MacOS/Notes\n" if self.runs else "")
        if c[0] == "/usr/bin/plutil":
            return ran("com.example.notes\n")
        if c[0] == "/bin/cat":
            return ran(self.requests)
        self.done.append(c[0])
        return ran()


KEEPING = ["~/a.txt", "~/b.txt"]
LOOK_OLD = ASKED["the old one is there"][0]["installed"]["look"]


@pytest.fixture
def bundles(monkeypatch: pytest.MonkeyPatch, viy: Viy) -> None:
    """The applications of the samples are not on this Mac."""
    viy.own["permissionsLost"] = lambda **about: "why"
    monkeypatch.setattr("viytest._vm.VM.install", lambda self, app: self._copy("to_vm", app, "/Applications/Notes.app", True))


def test_an_update_and_what_became_of_it(bundles: None) -> None:
    r = Installed(LOOK_OLD)
    u = r.vm().update(OLD, NEW, keeping=KEEPING)
    # The settings are read when it has written them, and before the new one is there.
    assert r.done == ["quit", "settings", "copy to /Applications/Notes.app"]
    assert (u.version, u.build, u.path, u.app.called, u.keeps_permissions) == ("2.0", "2", "/Applications/Notes.app", "com.example.notes", False)
    assert str(u) == "Notes 1.0 (1) → Notes 2.0 (2), permissions are lost: why"
    u.expect_nothing_old(within=0)
    r.data = ASKED["data after"][0]["data"]
    assert [str(c) for c in u.changes()] == ["the setting added is new", "the setting name is gone", "the setting theme has changed", "the file /Users/test/a.txt is gone", "the file /Users/test/b.txt has changed",
                                             "the file /Users/test/Library/Application Support/Notes/log is gone"]
    assert message(lambda: u.expect_data_kept(allowing=["theme", "*/Notes/log"])) == "Notes 1.0 (1) → Notes 2.0 (2) did not keep everything:\n- the setting name is gone\n- the file /Users/test/a.txt is gone\n- the file /Users/test/b.txt has changed"
    u.expect_data_kept(allowing=["theme", "name", "/Users/*"])
    with pytest.raises(TypeError, match="allowing is a list"):
        u.expect_data_kept(allowing="theme")
    r.look = ASKED["the old one runs on"][0]["oldParts"]["now"]
    assert u.old_parts() == ["process 7 has been running since before the update: /Applications/Notes.app/Contents/MacOS/Notes"]
    assert "left something of the old version after 0 s:\n- process 7" in message(lambda: u.expect_nothing_old(within=0))


def test_one_that_does_not_quit_is_told(bundles: None, monkeypatch: pytest.MonkeyPatch) -> None:
    """Seen with LuLu, which asks "Quit LuLu?" when it is in front."""
    r = Installed(LOOK_OLD)
    r.quits = False
    vm = r.vm()
    monkeypatch.setattr(vm, "_poll", lambda within, look, **more: look())
    assert "Maybe it asks something: whether to quit at all" in message(lambda: vm.update(OLD, NEW))


def test_the_question_of_macos_about_the_guest_tools_is_answered(bundles: None) -> None:
    """Seen on 15.6.1 and 26.6.2 with TextEdit: until somebody answers, ``defaults export`` has no end."""
    r = Installed(LOOK_OLD)
    r.runs = False
    r.questions = 2
    u = r.vm().update(OLD, NEW, keeping=KEEPING)
    assert r.done == ["allow", "allow", "settings", "copy to /Applications/Notes.app"]
    r.questions = 1
    # The guest tools need some seconds to be sure, and a slow VM more than the first try gives them.
    r.sure_after = 20
    r.data = ASKED["data after"][0]["data"]
    assert str(u.changes()[0]) == "the setting added is new" and r.questions == 0


@pytest.mark.parametrize("told, asker", [(False, "com.apple.UserNotificationCenter"), (True, "com.example.editor")])
def test_only_the_question_of_macos_is_answered(bundles: None, told: bool, asker: str) -> None:
    """Nothing is clicked when the command only takes long, or when the name is in a window of somebody else."""
    r = Installed(LOOK_OLD)
    r.runs, r.questions, r.told, r.asker = False, 1, told, asker
    r.vm().update(OLD, NEW)
    assert r.questions == 1 and "allow" not in r.done


def test_an_update_goes_on_when_macos_lets_nobody_into_the_sandbox(bundles: None) -> None:
    """Seen on 27.3.1 with TextEdit: no question comes, and ``defaults export`` alone would say that there are no settings."""
    r = Installed(LOOK_OLD)
    r.refused = "ls: /Users/admin/Library/Containers/com.example.notes/Data: Operation not permitted\n"
    u = r.vm().update(OLD, NEW)
    assert u.version == "2.0"
    assert message(u.expect_data_kept) == f"The settings of com.example.notes could not be read: {r.refused}"
    # Whoever names files asks for the data, and is told before anything has changed.
    r = Installed(LOOK_OLD)
    r.refused = "no"
    assert message(lambda: r.vm().update(OLD, NEW, keeping=KEEPING)) == "The settings of com.example.notes could not be read: no" and r.done == ["quit", "settings"]


def test_what_an_installer_has_put_there_is_handed_over(tmp_path: Path) -> None:
    """Seen on 13.6: a user may write into /Applications, and still can't move aside what an installer has put there."""
    info = tmp_path / "Notes.app/Contents/Info.plist"
    info.parent.mkdir(parents=True)
    info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.notes"}))
    r = MadeUpRunner()
    r.vm().install(tmp_path / "Notes.app")
    order = [(m, p.get("command", [""])[-1]) for m, p in r.calls if m in ("vm.exec_root", "vm.copy")]
    assert order == [("vm.exec_root", "/Applications/Notes.app"), ("vm.copy", "")]
    assert "chown -R" in r.of("vm.exec_root")[0]["command"][2]


def test_an_update_of_one_that_runs(bundles: None) -> None:
    r = Installed(LOOK_OLD)
    r.vm().update(OLD, NEW, by="replacing_while_running", keeping=KEEPING)
    assert "quit" not in r.done


def test_messages_say_what_is_wrong_with_an_update(bundles: None) -> None:
    assert message(lambda: Installed("").vm().update(OLD, NEW)) == "There is no /Applications/Notes.app in the VM. Install it first: vm.install(old)."
    r = Installed(LOOK_OLD, update_works=False)
    assert message(lambda: r.vm().update(OLD, NEW, keeping=KEEPING)) == "/Applications/Notes.app is 1.0 (1), and not Notes 2.0 (2) of Notes-2.0.zip."
    package = AppVersion._of({**NEW._json, "installer": "file:///releases/Notes%202.pkg"})
    assert 'update by "installer"' in message(lambda: r.vm().update(OLD, package, by="replacing"))
    assert "has no installer package" in message(lambda: r.vm().update(OLD, NEW, by="installer"))
    with pytest.raises(ValueError, match="replacing_while_running"):
        r.vm().update(OLD, NEW, by="sparkle")
    with pytest.raises(TypeError, match="keeping is a list"):
        r.vm().update(OLD, NEW, keeping="~/a.txt")


def test_a_package_is_installed_as_root(viy: Viy) -> None:
    r, package = Installed(LOOK_OLD), AppVersion._of({**OLD._json, "installer": "file:///releases/Notes%201.pkg"})
    viy.own["installed"] = lambda **about: {"version": "1.0", "build": "1"}
    assert r.vm().install(package).called == "com.example.notes"
    copied, = r.of("vm.copy")
    assert copied["hostPath"] == "/releases/Notes 1.pkg" and re.fullmatch(r"/private/tmp/viy-[0-9a-f]{8}\.pkg", copied["vmPath"])
    installer = next(p for p in r.of("vm.exec_root") if p["command"][0] == "/usr/sbin/installer")
    assert installer == {"command": ["/usr/sbin/installer", "-allowUntrusted", "-pkg", copied["vmPath"], "-target", "/"], "timeout": 600, "root": True}

    usual = r.answer
    r.answer = lambda method, params: {"status": 1, "output": "installer: The install failed.\n", "errors": ""} if params.get("command", [""])[0] == "/usr/sbin/installer" else usual(method, params)
    assert message(lambda: r.vm().install(package)) == "Notes 1.pkg was not installed: installer ended with 1.\ninstaller: The install failed."


def test_one_that_updates_itself(bundles: None, viy: Viy, tmp_path: Path) -> None:
    file = tmp_path / "Notes.zip"
    file.write_bytes(b"archive")
    new, checked = AppVersion._of({**NEW._json, "file": file.as_uri()}), []
    viy.own.update(sparkleCheck=lambda **about: checked.append(about["signature"]), sparkleFiles=lambda **about: {"feed": f"feed {about['length']} {about['signature']}", "server": f"server {about['port']}"},
                   installed=lambda version, path, look: answered({"installed": {"version": OLD._json if version == OLD._json else NEW._json, "path": path, "look": look}}))
    r = Installed(LOOK_OLD)
    feed: List[str] = []
    usual = r.answer

    def answer(method: str, params: Any) -> Any:
        if method == "vm.copy" and params["vmPath"].endswith(("appcast.xml", "httpd.conf")):
            feed.append(Path(params["hostPath"]).read_text())
        if method == "vm.exec" and params.get("command", [""])[0] == "/usr/bin/open":
            r.runs = True
        return usual(method, params)

    r.answer = answer
    seen: List[str] = []

    def steps(app: Any) -> None:
        seen.append(app.called)
        r.look = ASKED["the new one is there"][0]["installed"]["look"]

    u = r.vm().update(OLD, new, by=Sparkle("sig", steps, arguments=["-quiet"]), keeping=KEEPING, within=1)
    start = next(p["command"] for p in r.of("vm.exec") if p["command"][0] == "/usr/bin/open")
    port = feed[1].split()[1]
    assert checked == ["sig"] and seen == ["com.example.notes"] and u.version == "2.0" and feed[0] == "feed 7 sig"
    assert start[-6:] == ["--args", "-SUFeedURL", f"http://localhost:{port}/appcast.xml", "-SUEnableAutomaticChecks", "NO", "-quiet"]
    stop = r.of("vm.exec")
    assert any("-k stop; rm -rf /private/tmp/viy-feed-" in p["command"][-1] for p in stop)

    silent = Installed(LOOK_OLD)
    text = message(lambda: silent.vm().update(OLD, new, by=Sparkle("sig", lambda app: None), keeping=KEEPING, within=0))
    assert text == "Notes 1.0 (1) did not update itself to Notes 2.0 (2) in 0 s after the steps. " + ASKED["what sparkle did"][1]


# Commands


def shell(*answers: Any) -> MadeUpRunner:
    r, left = MadeUpRunner(), list(answers)
    r.answer = lambda method, params: dict(zip(("status", "output", "errors", "timedOut"), left.pop(0) if len(left) > 1 else left[0])) if method == "vm.exec" else None
    return r


def test_a_command_is_repeated_until_it_is_so() -> None:
    r = shell((1, "", "none"), (0, "Hel", ""), (0, "Hello there", ""))
    r.vm().expect_run("cat a", output="Hello")
    # It is a look and no action: events before it still count.
    assert [m for m, _ in r.calls] == ["vm.exec"] * 3 and r.calls[0][1] == {"shell": "cat a", "timeout": 10}
    shell((1, "", "")).vm().expect_run("test -e a", status=1)


@pytest.mark.parametrize("answer, more, told", [
    ((2, "Bye\n", "no such file"), {"output": "Hello"}, 'Waited 0 s in vain for: cat a to write "Hello".\nIt ended with 2 and wrote: Bye\nErrors: no such file'),
    ((1, "", ""), {}, "Waited 0 s in vain for: cat a to end with 0.\nIt ended with 1 and wrote nothing."),
    ((137, "x" * 501, "", True), {}, "Waited 0 s in vain for: cat a to end with 0.\nIt did not end."),
    ((1, "x" * 501, ""), {}, f"Waited 0 s in vain for: cat a to end with 0.\nIt ended with 1 and wrote: {'x' * 500}…"),
])
def test_a_command_that_fails_tells_what_it_wrote(answer: Any, more: Any, told: str) -> None:
    assert message(lambda: shell(answer).vm().expect_run("cat a", within=0, **more)) == told


def test_a_text_is_pasted_where_the_focus_is() -> None:
    r = MadeUpRunner()
    r.vm().paste("Grüße")
    assert r.inputs == [{"action": "paste", "text": "Grüße"}]


def test_one_application_in_another_language() -> None:
    r = MadeUpRunner()
    r.vm().launch("TextEdit", language="uk", region="UA", arguments=["-x"])
    assert next(p["command"] for p in r.of("vm.exec") if p["command"][0] == "/usr/bin/open")[-6:] == ["--args", "-AppleLanguages", '("uk")', "-AppleLocale", "uk_UA", "-x"]
