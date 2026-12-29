"""Whole runs of pytest on a made-up Mac."""
from __future__ import annotations

import os
import re
import signal
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any, Callable, List, Optional

import pytest

from made_up_mac import QUESTIONS, MadeUpMac
from viytest import ViyError

Run = Callable[..., Any]


def text(result: Any) -> str:
    return result.stdout.str() + result.stderr.str()


# The line of the step


def test_a_failure_shows_the_step_of_the_test(run: Run, mac: MadeUpMac) -> None:
    r = run('''
@viytest.vm("sequoia")
def test_deletes(vm):
    window = vm.app("TextEdit").window(id="main")
    window.button("Delete").click(within=0)
''')
    r.assert_outcomes(failed=1)
    r.stdout.fnmatch_lines(['>       window.button("Delete").click(within=0)', 'E       viytest.VMTestError: No button "Delete" inside window with id "main" (in TextEdit) after 0 s.', 'E       Buttons there: "Save", "Save as"', "test_app.py:7: VMTestError"])
    assert "viytest/_" not in text(r) and "plugin.py" not in text(r) and "During handling" not in text(r)


def test_a_failure_in_a_helper_shows_the_way_to_it(run: Run) -> None:
    r = run('''
def save(window):
    window.button("Delete").click(within=0)

@viytest.vm("sequoia")
def test_deletes(vm):
    save(vm.app("TextEdit").window(id="main"))

@viytest.vm("sequoia")
def test_a_slip(vm):
    vm.app("TextEdit").button("Save").expect()
''')
    r.assert_outcomes(failed=2)
    r.stdout.fnmatch_lines(["test_app.py:9: ", "test_app.py:5: VMTestError", "*TypeError: Say what is meant*", "test_app.py:13: TypeError"])
    assert "viytest/_" not in text(r)


# Who shares a machine


@pytest.mark.parametrize("body, machines", [
    ('@viytest.vm("sequoia")\nclass TestA:\n    def test_1(self, vm): pass\n    def test_2(self, vm): pass\n', 1),
    ('@viytest.vm("sequoia")\nclass TestA:\n    def test_1(self, vm): pass\n@viytest.vm("sequoia")\nclass TestB:\n    def test_2(self, vm): pass\n', 2),
    ('@viytest.vm("sequoia")\nclass Base:\n    def test_1(self, vm): pass\nclass TestA(Base): pass\nclass TestB(Base): pass\n', 2),
    ('pytestmark = viytest.vm("sequoia")\nclass TestA:\n    def test_1(self, vm): pass\ndef test_2(vm): pass\n', 1),
    ('pytestmark = viytest.vm("sequoia")\ndef test_1(vm): pass\n@viytest.vm("golden")\ndef test_2(vm): assert vm.image == "golden"\n', 2),
    ('@viytest.vm("sequoia")\ndef test_1(vm): pass\n@viytest.vm("sequoia")\ndef test_2(vm): pass\n', 2),
    ('own = viytest.vm("sequoia")\n@own\ndef test_1(vm): pass\n@own\ndef test_2(vm): pass\n', 2),
    ('@viytest.vm("sequoia")\n@pytest.mark.parametrize("n", [1, 2, 3])\ndef test_1(vm, n): pass\n', 1),
    ('@viytest.vm("sequoia", fresh="each_test")\nclass TestA:\n    def test_1(self, vm): pass\n    def test_2(self, vm): pass\n', 2),
    ('@viytest.vm("sequoia", fresh="after_failure")\nclass TestA:\n    def test_1(self, vm): pass\n    def test_2(self, vm): pass\n', 1),
    # A test between them that needs no machine.
    ('@viytest.vm("sequoia")\nclass TestA:\n    def test_1(self, vm): pass\n    def test_2(self): pass\n    def test_3(self, vm): pass\n', 1),
])
def test_who_shares_a_machine(run: Run, mac: MadeUpMac, body: str, machines: int) -> None:
    r = run(body)
    assert r.ret == 0, text(r)
    assert len(mac.made) == machines and not mac.there and mac.most == 1
    assert all(re.fullmatch(r"test-(sequoia|golden)-[a-z0-9]{4}", m.name) and m.owner == os.getpid() for m in mac.made)


FAILS_FIRST = '''
@viytest.vm("sequoia"{more})
class TestA:
    def test_1(self, vm): vm.app("TextEdit").button("Delete").click(within=0)
    def test_2(self, vm): pass
    def test_3(self, vm): vm.app("TextEdit").button("Delete").click(within=0)
'''


@pytest.mark.parametrize("more, machines", [("", 1), (', fresh="after_failure"', 2)])
def test_after_a_failure(run: Run, mac: MadeUpMac, more: str, machines: int) -> None:
    run(FAILS_FIRST.format(more=more)).assert_outcomes(passed=1, failed=2)
    assert len(mac.made) == machines and not mac.there


def test_between_two_tests(run: Run, mac: MadeUpMac) -> None:
    r = run('''
def clean(vm): vm.run("rm -f ~/Documents/*")

@viytest.vm("sequoia", network=True, between=clean)
class TestA:
    def test_1(self, vm):
        vm.launch("TextEdit")
        vm.network.set(offline=True)
    def test_2(self, vm): vm.run("after")
''')
    r.assert_outcomes(passed=2)
    machine = mac.made[0]
    done = [p.get("shell") or p["command"][0] for p in machine.runner.of("vm.exec") if p.get("command", [""])[0] != "/bin/ps"]
    assert machine.network and done[-3:] == ["/bin/kill", "rm -f ~/Documents/*", "after"] and list(machine.programs) == [100]
    assert machine.runner.of("vm.net_set") == [{"offline": True}, {"reset": True}]


def test_a_machine_that_was_not_tidied_up_is_not_used(run: Run, mac: MadeUpMac) -> None:
    r = run('''
def clean(vm): vm.app("TextEdit").button("Delete").click(within=0)

@viytest.vm("sequoia", between=clean)
class TestA:
    def test_1(self, vm): pass
    def test_2(self, vm): pass
''')
    r.assert_outcomes(passed=2)
    assert len(mac.made) == 2 and "could not be tidied up after the test, taking a new VM: No button" in text(r)


def test_a_machine_that_dies_fails_its_test_and_not_the_next(run: Run, mac: MadeUpMac) -> None:
    def die(machine: Any, method: str, params: Any) -> None:
        if params.get("shell") == "panic":
            machine.die()

    mac.answer = die
    r = run('''
@viytest.vm("sequoia")
class TestA:
    def test_1(self, vm): vm.run("panic")
    def test_2(self, vm): vm.run("ls")
''')
    r.assert_outcomes(passed=1, failed=1)
    assert len(mac.made) == 2 and not mac.there
    r.stdout.fnmatch_lines(["*VMTestError: vm_failed: *", "test_app.py:6: VMTestError"])
    assert "does not answer, taking a new VM" in text(r)


# When there is no machine


def test_without_a_machine_the_others_do_not_wait_again(run: Run, mac: MadeUpMac) -> None:
    def refuse(words: List[str]) -> None:
        if words[0] == "start":
            raise ViyError("vm_failed", "The disk is full.")

    mac.command = refuse
    r = run('@viytest.vm("sequoia")\nclass TestA:\n    def test_1(self, vm): pass\n    def test_2(self, vm): pass\n')
    r.assert_outcomes(errors=2)
    assert len(mac.made) == 1 and not mac.there
    assert text(r).count("The VM is not ready for the test. vm_failed: The disk is full.") >= 2 and "_machine.py" not in text(r)


def test_steps_that_prepare_an_image_have_their_line(run: Run, mac: MadeUpMac) -> None:
    r = run('''
def install(vm):
    vm.app("TextEdit").button("Install").click(within=0)

@viytest.vm(viytest.Image("sequoia").prepared("probe", install))
def test_1(vm): pass
''')
    r.assert_outcomes(errors=1)
    r.stdout.fnmatch_lines(['>*vm.app("TextEdit").button("Install").click(within=0)', "test_app.py:5: VMTestError"])
    assert not mac.there and not mac.prepared and "_machine.py" not in text(r)


def test_a_prepared_image_is_made_once(run: Run, mac: MadeUpMac, pytester: pytest.Pytester) -> None:
    app = pytester.mkdir("My.app")
    (app / "x").write_text("1")
    body = f'''
def install(vm): vm.run("install")

@viytest.vm(viytest.Image("sequoia").prepared("my app", install, inputs=[{str(app)!r}]))
def test_1(vm): assert vm.image == "sequoia"
'''
    for _ in range(2):
        run(body).assert_outcomes(passed=1)
    first, = mac.prepared
    assert re.fullmatch("prepared-my-app-[0-9a-f]{8}", first) and [m.image for m in mac.made] == ["sequoia", first, first] and not mac.there
    (app / "x").write_text("2")
    r = run(body)
    r.assert_outcomes(passed=1)
    assert len(mac.prepared) == 1 and first not in mac.prepared and f"the prepared image {first} was out of date" in text(r)


def test_waiting_for_a_free_place(run: Run, mac: MadeUpMac, monkeypatch: pytest.MonkeyPatch) -> None:
    tries = 0

    def full(words: List[str]) -> None:
        nonlocal tries
        tries += words[0] == "start"
        if words[0] == "start" and tries != 2:
            raise ViyError("vm_limit", "x")

    mac.command = full
    body = '@viytest.vm("sequoia")\ndef test_1(vm): pass\n'
    r = run(body)
    r.assert_outcomes(passed=1)
    assert "waiting for a free place: work-1, work-2 are running" in text(r)
    after = re.search(r"is ready after ([\d.]+) s", text(r))
    assert after and float(after[1]) < 2, "it waited two seconds for the place, and they are no part of its start"
    monkeypatch.setenv("VIY_TEST_WAIT", "0.1")
    r = run(body)
    r.assert_outcomes(errors=1)
    assert "macOS allows two VMs at a time, and work-1, work-2 are running" in text(r)


def test_other_tests_have_the_machine(run: Run, mac: MadeUpMac, monkeypatch: pytest.MonkeyPatch) -> None:
    import fcntl

    monkeypatch.setenv("VIY_TEST_WAIT", "0.1")
    with mac.lock.open("w") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        r = run('@viytest.vm("sequoia")\ndef test_1(vm): pass\n')
    r.assert_outcomes(errors=1)
    assert "Other tests did not free the test VM in 0.1 s. VIY_TEST_WAIT" in text(r) and not mac.made


def test_another_version_of_viyvm(run: Run, mac: MadeUpMac) -> None:
    mac.version = "9.0.0"
    r = run('@viytest.vm("sequoia")\ndef test_1(vm): pass\n')
    r.assert_outcomes(errors=1)
    assert "are of different versions" in text(r) and not mac.made


def test_no_such_image(run: Run, mac: MadeUpMac) -> None:
    r = run('@viytest.vm("tahoe")\ndef test_1(vm): pass\n')
    r.assert_outcomes(errors=1)
    assert 'There is no image "tahoe". There are: sequoia, golden.' in text(r)


def test_the_image_of_the_environment(run: Run, mac: MadeUpMac, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("VIY_TEST_IMAGE", "golden")
    run('@viytest.vm(viytest.Image.from_environment("sequoia"))\ndef test_1(vm): assert vm.image == "golden"\n').assert_outcomes(passed=1)


# Marks


def test_versions_of_macos_are_skipped_without_a_machine(run: Run, mac: MadeUpMac) -> None:
    r = run('''
@viytest.vm("sequoia")
class TestA:
    @viytest.macos(26)
    def test_new(self, vm): pass
    @viytest.macos(13, 14)
    def test_old(self, vm): pass
    @viytest.macos(13, 15)
    def test_this(self, vm): pass

@viytest.macos(27)
@viytest.vm("sequoia")
class TestB:
    def test_all(self, vm): pass
''', "-rs", "--strict-markers")
    r.assert_outcomes(passed=1, skipped=3)
    assert len(mac.made) == 1 and "not for this version of macOS (15)" in text(r)


def test_marks_that_are_missing_or_wrong(run: Run, mac: MadeUpMac) -> None:
    r = run('def test_1(vm): pass\n@viytest.macos(27)\ndef test_2(): pass\n')
    r.assert_outcomes(errors=2)
    assert "The fixture vm needs viytest.vm(…)" in text(r) and "viytest.macos(…) needs viytest.vm(…)" in text(r) and not mac.made
    assert "is made with viytest.vm" in text(run('@pytest.mark.vm("sequoia")\ndef test_1(vm): pass\n'))


# Order, choice, interruption


THREE = '''
@viytest.vm("sequoia")
class TestA:
    def test_1(self, vm): assert False
    def test_2(self, vm): pass

@viytest.vm("golden")
class TestB:
    def test_3(self, vm): pass
'''


def test_the_first_failure_ends_the_run(run: Run, mac: MadeUpMac) -> None:
    run(THREE, "-x").assert_outcomes(failed=1)
    assert len(mac.made) == 1 and not mac.there


def test_a_choice_of_tests(run: Run, mac: MadeUpMac) -> None:
    run(THREE, "-k", "test_3").assert_outcomes(passed=1, deselected=2)
    assert [m.image for m in mac.made] == ["golden"] and not mac.there


def test_a_fixture_that_fails(run: Run, mac: MadeUpMac) -> None:
    r = run('''
@pytest.fixture
def notes(vm):
    return vm.app("TextEdit").window("Other").info(within=0)

@viytest.vm("sequoia")
class TestA:
    def test_1(self, notes): pass
    def test_2(self, vm): pass
''')
    r.assert_outcomes(errors=1, passed=1)
    assert len(mac.made) == 1 and not mac.there and "screen.png" in text(r) and "test_app.py:6: VMTestError" in text(r)


SLOW = '@viytest.vm("sequoia")\ndef test_1(vm):\n    vm.run("ready")\n    import time; time.sleep(60)\n'


@pytest.mark.parametrize("sent, while_starting", [(signal.SIGINT, False), (signal.SIGINT, True), (signal.SIGKILL, False)])
def test_an_interrupted_run(mac: MadeUpMac, pytester: pytest.Pytester, sent: signal.Signals, while_starting: bool) -> None:
    def boot(words: List[str]) -> None:
        if while_starting and words[0] == "start":
            mac.made[0].start()
            mac.made[0].runner.call("vm.exec", {"shell": "ready"})
            time.sleep(2)
            raise ViyError("vm_failed", "It was deleted.")

    mac.command = boot
    pytester.makepyfile(test_app="import viytest\n" + SLOW)
    from conftest import _INSTALLED

    p = subprocess.Popen([sys.executable, "-m", "pytest", *([] if _INSTALLED else ["-p", "viytest.plugin"])],
                         # A shell lets what it starts in the background ignore Ctrl-C.
                         preexec_fn=lambda: signal.signal(signal.SIGINT, signal.default_int_handler), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        end = time.monotonic() + 30
        while not (mac.made and any(c.get("shell") == "ready" for c in mac.made[0].runner.of("vm.exec"))):
            assert time.monotonic() < end and p.poll() is None
            time.sleep(0.05)
        p.send_signal(sent)
        out = p.communicate(timeout=30)[0]
    finally:
        p.kill()
    assert mac.made[0].owner == p.pid
    if sent == signal.SIGINT:
        assert not mac.there and "KeyboardInterrupt" in out
    else:
        # The machine switches itself off, because its owner is gone, and the next tests delete it. That is a matter of the runner; what counts here is that the next ones get their turn.
        assert mac.there
        import fcntl

        with mac.lock.open() as f:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)


def test_workers_take_turns(run: Run, mac: MadeUpMac, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    pytest.importorskip("xdist")
    monkeypatch.setenv("VIY_TEST_REPORT", str(tmp_path / "report"))
    body = "".join(f'@viytest.vm("sequoia")\nclass Test{c}:\n    def test_1(self, vm): vm.run("sleep")\n    def test_2(self, vm): vm.screenshot("{c}")\n' for c in "ABC")
    r = run(body, "-n", "2", "--dist", "loadscope", "--junitxml", str(tmp_path / "junit.xml"), apart=True)
    r.assert_outcomes(passed=6)
    assert mac.most == 1 and len(mac.made) == 3 and not mac.there
    assert len(attachments(tmp_path / "junit.xml")) == 3


# The report


def attachments(file: Path) -> List[str]:
    return [p.attrib["value"] for p in ET.parse(file).iter("property") if p.attrib["name"] == "attachment"]


@pytest.mark.parametrize("family", ["xunit1", "xunit2"])
def test_the_report_of_a_failure(run: Run, mac: MadeUpMac, monkeypatch: pytest.MonkeyPatch, tmp_path: Path, family: str) -> None:
    monkeypatch.setenv("VIY_TEST_REPORT", str(tmp_path / "report"))
    r = run('''
@viytest.vm("sequoia", network=True, record=True)
class TestA:
    def test_fails(self, vm):
        vm.screenshot("before")
        assert 1 == 2
    def test_passes(self, vm): vm.screenshot("fine")
    @pytest.mark.xfail
    def test_is_known(self, vm): assert False
''', "-o", f"junit_family={family}", "--junitxml", str(tmp_path / "junit.xml"))
    r.assert_outcomes(failed=1, passed=1, xfailed=1)
    names = attachments(tmp_path / "junit.xml")
    here = "test_app.py.TestA.test_"
    assert names == [f"{here}fails/{n}" for n in ("before.png", "film.mp4", "screen.png", "state.txt", "elements.txt", "events.txt", "connections.txt")] + [f"{here}passes/fine.png", f"{here}passes/film.mp4", f"{here}is_known/film.mp4"]
    assert all((tmp_path / "report" / n).is_file() for n in names)
    failed = tmp_path / "report" / f"{here}fails"
    assert "made from sequoia, macOS 13.6" in (failed / "state.txt").read_text() and '    StaticText = "rule 12"' in (failed / "elements.txt").read_text() and (failed / "film.mp4").read_bytes() == b"FILM"
    r.stdout.fnmatch_lines(["*- ViyVM -*", "How it was then:", f"*{here}fails/screen.png"])


def test_without_a_folder_the_report_goes_to_that_of_pytest(run: Run, tmp_path: Path, pytester: pytest.Pytester) -> None:
    r = run(FAILS_FIRST.format(more=""), "--junitxml", str(tmp_path / "junit.xml"))
    file = re.search(r"^  (/.*/viytest/test_app\.py\.TestA\.test_1/screen\.png)$", text(r), re.M)
    assert file and Path(file[1]).is_file() and not attachments(tmp_path / "junit.xml")


def test_a_part_of_the_report_that_can_not_be_read(run: Run, mac: MadeUpMac) -> None:
    def refuse(machine: Any, method: str, params: Any) -> None:
        if method == "vm.elements" and params.get("scope") == "screen":
            raise ViyError("timeout", "The guest is silent.")

    mac.answer = refuse
    r = run('@viytest.vm("sequoia")\ndef test_1(vm): assert False\n')
    assert "elements.txt.error.txt" in text(r) and "events.txt" in text(r)


@pytest.mark.parametrize("silent", [False, True])
def test_only_a_silent_agent_is_asked_where_it_waits(run: Run, mac: MadeUpMac, silent: bool) -> None:
    def state(machine: Any, method: str, params: Any) -> None:
        if silent:
            machine.runner.state = {"unavailable": {"windows": "timeout"}}

    mac.answer = state
    r = run('@viytest.vm("sequoia")\ndef test_1(vm): assert False\n')
    assert bool(mac.made[0].runner.of("vm.exec_root")) == silent == ("agent.txt" in text(r))


def test_that_the_picture_is_old_is_told_beside_it(run: Run, mac: MadeUpMac, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.setenv("VIY_TEST_REPORT", str(tmp_path))

    def state(machine: Any, method: str, params: Any) -> None:
        machine.runner.state = {"frozen": 42.3}

    mac.answer = state
    run('@viytest.vm("sequoia")\ndef test_1(vm): assert False\n')
    assert "\nthe picture of the screen is 42 s old: " in next(tmp_path.glob("*/state.txt")).read_text()


def test_the_machine_of_the_first_failure_is_kept(run: Run, mac: MadeUpMac) -> None:
    r = run(FAILS_FIRST.format(more=", keep_on_failure=True"))
    r.assert_outcomes(passed=1, failed=2)
    assert mac.kept == [mac.made[0].name] and len(mac.made) == 2 and not mac.there
    assert f"{mac.made[0].name} was saved at the failure: viy start {mac.made[0].name}" in text(r)


def test_the_report_of_steps_has_no_account(run: Run, mac: MadeUpMac) -> None:
    mac.answer = lambda machine, method, params: {"outcome": "interrupted", "value": "secret-value"} if method == "vm.type_credential" else None
    r = run('@viytest.vm("sequoia")\ndef test_1(vm): vm.type_credential("test-user", "password")\n')
    r.assert_outcomes(failed=1)
    assert 'Typing password of "test-user" was interrupted' in text(r) and "secret-value" not in text(r)


def test_a_saved_desktop(run: Run, mac: MadeUpMac) -> None:
    body = '''
@viytest.vm("sequoia", fresh="each_test", start="saved", conditions=[viytest.VMCondition.language("uk"), viytest.VMCondition.appearance("dark")])
class TestA:
    def test_1(self, vm): pass
    def test_2(self, vm): pass
'''
    r = run(body)
    r.assert_outcomes(passed=2)
    # One booted and was saved, two went on from there; in the next run all do.
    assert [(m.saved, m.image) for m in mac.made] == [(False, "sequoia"), (True, "ready-1"), (True, "ready-1")] and not mac.there
    assert "saving a ready desktop of sequoia for this and later runs" in text(r) and "went on from a saved desktop after" in text(r)
    look = next(c for c in mac.commands if c[1] == "ready")
    assert look[2:] == ["sequoia", "--base", "sequoia", "--condition", '{"language": "uk"}', "--condition", '{"appearance": "dark"}']
    assert [m.runner.of("vm.conditions_set") for m in mac.made] == [[{"language": "uk", "appearance": "dark"}]] * 3
    run(body).assert_outcomes(passed=2)
    assert len(mac.made) == 5 and all(m.saved for m in mac.made[3:])
    mac.locked = True
    r = run(body)
    r.assert_outcomes(passed=2)
    assert text(r).count("booting instead of going on from a saved desktop: the screen of this Mac is locked") == 2 and not mac.made[-1].saved


def test_a_desktop_that_can_not_be_saved(run: Run, mac: MadeUpMac) -> None:
    mac.command = lambda words: {"image": None, "name": "ready-x", "gone": ["the saved desktop ready-9 is out of date, deleting it"], "problem": "The disk is almost full."} if words[1] == "ready" else None
    r = run('@viytest.vm("sequoia", start="saved")\ndef test_1(vm): pass\n')
    r.assert_outcomes(passed=1)
    assert "viytest: the saved desktop ready-9 is out of date, deleting it" in text(r) and "all machines of this run boot: The disk is almost full." in text(r)
    assert [m.saved for m in mac.made] == [False]


def test_conditions_that_do_not_come(run: Run, mac: MadeUpMac) -> None:
    failed = {"steps": [{"name": "accent", "outcome": "failed", "problem": "x"}], "state": {}}
    mac.answer = lambda machine, method, params: failed if method == "vm.conditions_set" else None
    r = run('@viytest.vm("sequoia", conditions=[viytest.VMCondition.accent("red")])\ndef test_1(vm): pass\n')
    r.assert_outcomes(errors=1)
    assert "The VM is not ready for the test. macOS 13.6 did not take every condition. accent: FAILED, x" in text(r) and not mac.there


def test_conditions_go_back_between_tests(run: Run, mac: MadeUpMac) -> None:
    run('''
@viytest.vm("sequoia", conditions=[viytest.VMCondition.appearance("dark")])
class TestA:
    def test_1(self, vm): vm.conditions.set(viytest.VMCondition.free_space(300))
    def test_2(self, vm): pass
    def test_3(self, vm): pass
''').assert_outcomes(passed=3)
    assert mac.made[0].runner.of("vm.conditions_set") == [{"appearance": "dark"}, {"freeSpace": 300_000_000}, {"appearance": "dark", "reset": True}]


def test_versions_are_parameters(run: Run, mac: MadeUpMac) -> None:
    """``viy`` is asked while pytest reads the file, and what it leaves out is told."""
    sample = next(q[1]["installed"]["version"] for q in QUESTIONS if "installed" in q[1])
    asked: List[Any] = []

    def answer(question: Any) -> Any:
        asked.append(question)
        if question["versions"]["path"].endswith("none"):
            raise ViyError("test_step", "There is no version of an application in none.")
        return {"versions": [sample, {**sample, "version": "1.9", "build": "1.9"}], "said": ["no application in x.zip, left out"]}

    mac.questions = answer
    r = run('''
@pytest.mark.parametrize("old", viytest.AppVersions("releases", "com.example.notes").last(1))
def test_1(old): assert old.version == "1.9" and old.file.name == "Notes-1.0.zip" and old.team == "ABCDE12345"
def test_2():
    with pytest.raises(viytest.VMTestError, match="^There is no version of an application in none.$"):
        viytest.AppVersions("none")
''', "-v")
    r.assert_outcomes(passed=2)
    assert "test_1[Notes 1.9] PASSED" in text(r) and "viytest: no application in x.zip, left out" in text(r) and not mac.made
    assert asked[0]["versions"]["ids"] == ["com.example.notes"] and asked[0]["versions"]["all"] is True and Path(asked[0]["versions"]["path"]).is_absolute()


# Machines on another Mac


def test_machines_on_another_mac(run: Run, mac: MadeUpMac, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("VIY_MAC", "studio")
    r = run(FAILS_FIRST.format(more=', keep_on_failure=True, start="saved"'))
    r.assert_outcomes(passed=1, failed=2)
    first = mac.made[0].name
    # Nothing about machines was done here.
    assert {c[1] for c in mac.commands} <= {"ask"} and [w[0] for w in mac.far].count("start") == 2 and ["keep", first] in [w[1:] for w in mac.far]
    assert "booting instead of going on from a saved desktop: on studio that is not possible yet" in text(r)
    assert f"{first} was saved at the failure: viy start {first} --mac studio" in text(r)
    assert mac.far.count(["lock"]) == mac.far.count(["unlock"]) == 2
    mac.far.clear()
    r = run('@viytest.vm("tahoe")\ndef test_1(vm): pass\n')
    assert 'There is no image "tahoe" on studio. There are: sequoia, golden.' in text(r)


def test_tests_on_the_other_mac_go_first(run: Run, mac: MadeUpMac, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("VIY_MAC", "studio")
    monkeypatch.setenv("VIY_TEST_WAIT", "0.6")
    mac.taken = True
    r = run('@viytest.vm("sequoia")\ndef test_1(vm): pass\n')
    r.assert_outcomes(errors=1)
    assert "waiting: other tests on studio use the test VM" in text(r) and "Other tests did not free the test VM in 0.6 s" in text(r)
    # What another one has is not given away.
    assert not mac.made and ["unlock"] not in mac.far


def test_the_other_mac_is_let_go_at_the_end(run: Run, mac: MadeUpMac, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("VIY_MAC", "studio")
    run('@viytest.vm("sequoia")\ndef test_1(vm): vm.screenshot("x")\n', apart=True).assert_outcomes(passed=1)
    end = time.monotonic() + 10
    while mac.far[-1] != ["end"] and time.monotonic() < end:
        time.sleep(0.05)
    assert mac.far[-1] == ["end"]


def test_the_examples_can_be_read(mac: MadeUpMac, pytester: pytest.Pytester) -> None:
    """They run on real machines only; here it is seen that they fit the library."""
    from conftest import _INSTALLED

    # Whether the versions of Probe are built or not, there is one test for them.
    mac.questions = lambda question: {"versions": [next(q[1]["installed"]["version"] for q in QUESTIONS if "installed" in q[1])], "said": []}
    r = pytester.runpytest_subprocess(*([] if _INSTALLED else ["-p", "viytest.plugin"]), "--collect-only", "-q", "-p", "no:cacheprovider", str(Path(__file__).parents[2] / "Examples/Python"))
    assert r.ret == 0 and "27 tests collected" in text(r), text(r)
