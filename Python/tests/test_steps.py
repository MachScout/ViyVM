"""What only Python has, and what goes on besides elements. The behavior shared with ViyTest is in test_samples.py."""
from __future__ import annotations

import re
import time
import traceback
from pathlib import Path
from typing import Any, List, Optional

import pytest

import viytest
from made_up import NOTES, MadeUpRunner, el, look, rect, win
from viytest import Condition, OSVersion, SystemExpectation, SystemMark, ViyError, VMCondition, VMTestError
from viytest._connection import Answer

def app(*looks: Any) -> viytest.App:
    return MadeUpRunner(*(looks or (NOTES,))).vm().app("TextEdit")


# Regular expressions and conditions


def test_a_regular_expression_is_searched_for() -> None:
    a = app()
    assert a.window(re.compile(r"\d+ changes$")).info(within=0).identifier == "main"
    assert a.button(re.compile(r"^Save$")).info(within=0).name == "Save"
    assert len(a.button(re.compile("Save")).all()) == 2
    assert a.row(re.compile(r"\b7$")).info(within=0).ref == "r2"
    assert a.text(re.compile("12")).info(within=0).text == "rule 12"
    a.text_field(id="email").expect(value=re.compile(r"@example\.com$"), within=0)
    with pytest.raises(VMTestError) as e:
        a.button(re.compile("^Load")).info(within=0)
    assert str(e.value).startswith("No button matching /^Load/ in TextEdit after 0 s.\nButtons there: ")
    with pytest.raises(VMTestError, match=re.escape('its value is "anna@example.com", expected to match /org$/ (waited 0 s)')):
        a.text_field(id="email").expect(value=re.compile("org$"), within=0)


def test_any_condition() -> None:
    a = app()
    assert a.element("Button", where=lambda e: (e.name or "").endswith("as")).info(within=0).name == "Save as"
    with pytest.raises(VMTestError, match="No button that meets the condition of the test in TextEdit"):
        a.element("Button", where=lambda e: False).info(within=0)

    def broken(e: viytest.ElementInfo) -> bool:
        return bool(e.name.nope)  # type: ignore[union-attr]

    with pytest.raises(AttributeError):
        a.element("Button", where=broken).info(within=5)


# Slips of the pen get an answer at once, before a machine is asked


@pytest.mark.parametrize("wrong, words", [
    (lambda a: a.element("AXButton"), '"Button", not "AXButton"'), (lambda a: a.element("textfield"), '"TextField", not "textfield"'), (lambda a: a.element("check_box"), '"CheckBox"'),
    (lambda a: a.button("Save", containing="S"), "not both"), (lambda a: a.button(3), "regular expression"), (lambda a: a.button("Save")[-1], "from 0"), (lambda a: bool(a.button("Save")), "only a way to look"),
    (lambda a: a.button("Save").expect(), "Say what is meant"), (lambda a: a.button("Save").expect(exists=False, value="x"), "together"), (lambda a: a.expect(), "one thing"),
    (lambda a: a._vm.grant("camera", "a.b"), "There are: full_disk_access"), (lambda a: Condition.event("window.open"), "window.opened"), (lambda a: a._vm.network.set(preset="4g"), "3g"),
    (lambda a: a._vm.network.dns("a.b", "10.0.0.1"), "list of addresses"), (lambda a: a._vm.network.block("a.b", how="kill"), "refuse"), (lambda a: viytest.vm("x", fresh="always"), "after_failure"), (lambda a: viytest.vm(3), "Image"),
    (lambda a: viytest.vm("x", start="saves"), "boot, saved"), (lambda a: viytest.vm("x", conditions=["dark"]), "VMCondition.language"), (lambda a: VMCondition.appearance("black"), "light, dark, auto"),
    (lambda a: VMCondition.accent("teal"), "graphite"), (lambda a: VMCondition.text_size("big"), "huge"), (lambda a: a._vm.conditions.set("dark"), "VMCondition"), (lambda a: a._vm.launch("TextEdit", language="Ukrainian"), "pt-BR"),
    (lambda a: SystemExpectation.added("file", "/x"), "files"), (lambda a: a._vm.expect_nothing_left(since="mark"), "mark_system"),
    (lambda a: a._vm.expect_system("/Applications/X.app", since=SystemMark("m")), "SystemExpectation"), (lambda a: a._vm.expect_system(since=SystemMark("m"), unknown=["permission"]), "permissions"),
    (lambda a: a._vm.expect_system(since=SystemMark("m"), allowing=[SystemExpectation.any("files", "*")]), "nothing_else"),
])
@pytest.mark.filterwarnings("ignore::pytest.PytestUnknownMarkWarning")
def test_a_slip_of_the_pen(wrong: Any, words: str) -> None:
    a = app()
    with pytest.raises((TypeError, ValueError)) as e:
        wrong(a)
    assert words in str(e.value) and not a._vm._runner.calls  # type: ignore[attr-defined]


def test_elements_are_not_counted_through() -> None:
    with pytest.raises(TypeError):
        list(app().button("Save"))  # type: ignore[call-overload]


def test_several_expectations_hold_together() -> None:
    field = lambda **k: [el(0, "TextField", "Name", **k)]
    app(field(value="a"), field(value="b", states=["disabled"]), field(value="b")).text_field("Name").expect(value="b", enabled=True, within=5)
    app(field(value="b")).text_field("Name").never(value="b", enabled=False, during=0.02)


# The line of the step


def test_an_error_says_nothing_of_the_library() -> None:
    try:
        app().button("Delete").click(within=0)
    except VMTestError as e:
        text = "".join(traceback.format_exception(type(e), e, e.__traceback__))
        assert "During handling" not in text and "direct cause" not in text and e.cause is None
    else:
        pytest.fail("no error")


def test_an_error_of_viyvm_is_told_for_a_person() -> None:
    r = MadeUpRunner(NOTES)

    def refuse(method: str, params: Any) -> Any:
        if method == "vm.elements":
            raise ViyError("accessibility_not_granted", "x")

    r.answer = refuse
    with pytest.raises(VMTestError, match="This image has no Accessibility permission") as e:
        r.vm().app("TextEdit").button("Save").click(within=0)
    assert e.value.cause is not None and e.value.cause.code == "accessibility_not_granted"


def test_every_module_is_hidden_from_tracebacks() -> None:
    folder = Path(viytest.__file__).parent
    for file in folder.glob("*.py"):
        if file.name != "_version.py":
            assert "\n__tracebackhide__ = True\n" in file.read_text(), file.name


def test_hints_can_be_read() -> None:
    import typing

    for of in (viytest.VM, viytest.Element, viytest.App, viytest.Network, viytest.Condition, viytest.Image):
        for name in dir(of):
            f = getattr(of, name)
            if not name.startswith("_") and callable(f):
                assert "return" in typing.get_type_hints(f, {**vars(viytest._vm), **vars(viytest._element), **vars(viytest._machine), **vars(viytest._network), "VM": viytest.VM}), f"{of.__name__}.{name}"
                assert f.__doc__ or of is viytest.Element or name in ("button", "check_box", "radio_button", "pop_up_button", "menu_item", "text_field", "text_area", "link", "group"), f"{of.__name__}.{name}"


# Waiting


def test_slow_answers_do_not_use_up_the_time() -> None:
    vm, looks = MadeUpRunner().vm(), 0
    vm._grace = 3

    def slow() -> Optional[bool]:
        nonlocal looks
        looks += 1
        if looks == 1:
            time.sleep(1.2)
        return True if looks > 1 else None

    assert vm._poll(0.5, slow)
    vm._grace = 0.3
    began = time.monotonic()
    assert vm._poll(0.1, lambda: None, unsure=lambda: True) is None
    assert 0.38 <= time.monotonic() - began < 3


def test_a_press_looks_again_when_the_element_turned_into_another() -> None:
    r = MadeUpRunner([el(0, "Button", "OK", ref="old")], [el(0, "Button", "OK", ref="new", actions=["press"])])

    def act(method: str, params: Any) -> Any:
        if method == "vm.element_action" and params["ref"] == "old":
            raise ViyError("stale_ref", "gone")
        if method == "vm.element_action" and params["action"] == "set_value":
            raise ViyError("action_unsupported", "no")

    r.answer = act
    r.vm().app("TextEdit").button("OK").press(within=1)
    assert [p["ref"] for p in r.of("vm.element_action")] == ["old", "new"]
    with pytest.raises(VMTestError, match=re.escape("can't do this through Accessibility (set_value). It can: press.")):
        r.vm().app("TextEdit").button("OK").set("x", within=0.1)


def test_a_field_gets_the_focus_by_a_click() -> None:
    field = lambda *s: el(1, "TextField", id="name", at=rect(50, 50, 100, 20), states=s)
    whole = el(0, "Window", "W", at=rect(0, 30, 400, 300))
    r = MadeUpRunner([whole, field()])
    r.windows = [win("w1", "TextEdit")]

    def focus(method: str, params: Any) -> Any:
        if method == "vm.input" and params["actions"][0]["action"] == "click":
            r.looks[0]["elements"][1]["states"] = ["focused"]

    r.answer = focus
    r.vm().app("TextEdit").text_field(id="name").type("x", within=1)
    assert [a["action"] for a in r.inputs] == ["click", "key", "type"]


# The whole machine


def test_events_count_since_the_last_action() -> None:
    r = MadeUpRunner()
    r.answer = lambda method, p: {"satisfied": p.get("since") == "r-7" and p["conditions"] == [{"kind": "event", "event": "window.opened"}], "seconds": 0, "found": []} if method == "vm.wait_for" else None
    vm, opened = r.vm(), Condition.event("window.opened")
    with pytest.raises(VMTestError, match=re.escape("Waited 1 s in vain for: the event window.opened.")):
        vm.expect(opened, within=1)
    vm.keys("cmd+n", "return")
    assert r.inputs == [{"action": "key", "keys": "cmd+n"}, {"action": "key", "keys": "return"}]
    vm.expect(opened, within=1)
    with pytest.raises(VMTestError, match=re.escape("Should not have happened in 1 s, but did: the event window.opened.")):
        vm.never(opened, during=1)


def test_conditions() -> None:
    assert Condition.window("Save", of="TextEdit", id="x") == Condition({"kind": "window", "app": "TextEdit", "title": "Save", "id": "x"}, 'a window of TextEdit "Save" with id "x"')
    assert Condition.app("X").gone.wait == {"kind": "app", "app": "X", "gone": True} and Condition.app("X").gone.gone.wait == {"kind": "app", "app": "X"}
    assert Condition.connection("*.example.com").wait == {"kind": "connection", "host": "*.example.com"} and Condition.lookup("a.b").wait == {"kind": "lookup", "host": "a.b"}
    assert Condition.text("Hi", region=viytest.Rect(1, 2, 3, 4)).wait == {"kind": "text", "text": "Hi", "region": rect(1, 2, 3, 4)}


def test_what_was_open_instead() -> None:
    r = MadeUpRunner()
    r.answer = lambda method, p: {"satisfied": False, "state": {"windows": [win("w1", "Notes", title="A"), win("w2", "Notes", title="Panel", layer=3), win("w3", "Dock", layer=20, overlay=True)], "apps": [{"pid": 1, "name": "Notes"}]}} if method == "vm.wait_for" else None
    with pytest.raises(VMTestError, match='Open windows: Notes "A", Notes "Panel"$'):
        r.vm().expect(Condition.window("B"), within=0)
    with pytest.raises(VMTestError, match="Running: Notes$"):
        r.vm().expect(Condition.app("B"), within=0)


def test_an_application_runs_and_ends() -> None:
    r = MadeUpRunner()
    a = r.vm().app("com.apple.textedit")
    a.expect(running=True, within=0)
    a.expect(active=True, within=0)
    with pytest.raises(VMTestError, match="com.apple.textedit is still running after 0 s. Running: TextEdit."):
        a.expect(running=False, within=0)
    a.kill()
    assert r.of("vm.exec") == [{"command": ["/bin/kill", "-9", "5"], "timeout": 30}]
    with pytest.raises(VMTestError, match="Notes is not running after 0 s"):
        r.vm().app("Notes").expect(running=True, within=0)


def opened(r: MadeUpRunner) -> List[List[str]]:
    return [p["command"] for p in r.of("vm.exec") if p["command"][0] == "/usr/bin/open"]


def test_launch() -> None:
    r = MadeUpRunner(look())
    a = r.vm().launch("TextEdit", arguments=["--x"], environment={"B": "2", "A": "1"})
    assert opened(r) == [["/usr/bin/open", "-F", "--env", "A=1", "--env", "B=2", "-a", "TextEdit", "--args", "--x"]] and a.called == "com.apple.TextEdit"
    # An identifier first; a name may have a dot too.
    r = MadeUpRunner(look())
    r.answer = lambda m, p: {"status": 1, "output": "", "errors": "no such identifier\n"} if m == "vm.exec" and "-b" in p["command"] else None
    r.vm().launch("com.apple.TextEdit")
    assert [w[2] for w in opened(r)] == ["-b", "-a"]


def test_a_path_that_does_not_open_is_tried_once() -> None:
    r = MadeUpRunner(look())
    r.answer = lambda m, p: {"status": 1, "output": "", "errors": "The file does not exist.\n"} if m == "vm.exec" else None
    with pytest.raises(VMTestError, match="/Applications/No.app did not open: The file does not exist."):
        r.vm().launch("/Applications/No.app")
    assert len(opened(r)) == 1


@pytest.mark.parametrize("kind, there", [("UIElement", True), ("Foreground", False)])
def test_an_application_of_the_menu_bar_never_comes_to_the_front(kind: str, there: bool) -> None:
    r = MadeUpRunner(look())
    r.front, r.apps = None, [{"pid": 9, "name": "Probe Bar", "bundleID": "com.example.bar"}]
    r.answer = lambda m, p: {"status": 0, "output": f'"ApplicationType"="{kind}"\n', "errors": ""} if m == "vm.exec" and p["command"][0].endswith("lsappinfo") else None
    if there:
        assert r.vm().launch("Probe Bar", within=1).called == "com.example.bar"
    else:
        with pytest.raises(VMTestError, match="did not come to the front in 0.1 s. In front: nothing."):
            r.vm().launch("Probe Bar", within=0.1)


def test_install(tmp_path: Path) -> None:
    import plistlib

    app_, r = tmp_path / "My App.app", MadeUpRunner()
    with pytest.raises(VMTestError, match="is not an application"):
        r.vm().install(app_)
    (app_ / "Contents").mkdir(parents=True)
    (app_ / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.my"}))
    assert r.vm().install(app_).called == "com.example.my"
    assert r.of("vm.copy") == [{"direction": "to_vm", "hostPath": str(app_), "vmPath": "/Applications/My App.app", "replace": True}]


def test_commands_and_files(tmp_path: Path) -> None:
    r = MadeUpRunner()
    vm = r.vm()
    assert vm.run("echo hi").status == 0 and vm.run(["/bin/echo", "a b"], timeout=5).output == ""
    vm.copy_to_vm(tmp_path / "a", "/tmp/a")
    vm.copy_from_vm("/tmp/b", tmp_path / "b", replace=True)
    assert r.of("vm.exec") == [{"shell": "echo hi", "timeout": 30}, {"command": ["/bin/echo", "a b"], "timeout": 5}]
    assert r.of("vm.copy") == [{"direction": "to_vm", "hostPath": str(tmp_path / "a"), "vmPath": "/tmp/a", "replace": False}, {"direction": "from_vm", "hostPath": str(tmp_path / "b"), "vmPath": "/tmp/b", "replace": True}]


def test_root_is_asked_for_by_name() -> None:
    """By a method of its own: a runner of before that knows no root says so then, and does not run it as the user."""
    r = MadeUpRunner()
    assert r.vm().run("whoami", as_root=True).status == 0 and r.vm().run(["/bin/rm", "-f", "/Library/a"], as_root=True, timeout=5).status == 0
    assert r.of("vm.exec") == [] and r.of("vm.exec_root") == [{"shell": "whoami", "timeout": 30, "root": True}, {"command": ["/bin/rm", "-f", "/Library/a"], "timeout": 5, "root": True}]


def test_permissions() -> None:
    r = MadeUpRunner()
    r.vm().grant("full_disk_access", "a.b")
    r.vm().revoke("accessibility", "a.b")
    assert r.of("vm.permission") == [{"permission": "full_disk_access", "app": "a.b"}, {"permission": "accessibility", "app": "a.b", "revoke": True}]
    unknown = MadeUpRunner()
    with pytest.raises(VMTestError, match=re.escape("viytest does not know how to grant Full Disk Access on macOS 12.7: the way was checked only on 13, 14, 15, 26 and 27.")):
        unknown.vm((12, 7)).grant("full_disk_access", "a.b")
    assert not unknown.calls


def test_accounts_go_past_the_test() -> None:
    r = MadeUpRunner([el(0, "Window", "W", at=rect(0, 30, 400, 300)), el(1, "TextField", id="login", ref="f", states=["focused"], at=rect(50, 50, 100, 20))])
    r.windows = [win("w1", "TextEdit")]
    r.answer = lambda m, p: {"outcome": "typed" if p["field"] != "x" else "interrupted"} if m == "vm.type_credential" else None
    r.vm().app("TextEdit").text_field(id="login").type_credential("test-user", "username", submit=True)
    r.vm().type_credential("macos", "password")
    assert r.of("vm.type_credential") == [{"account": "test-user", "field": "username", "submit": True, "ref": "f"}, {"account": "macos", "field": "password", "submit": False}]
    with pytest.raises(VMTestError, match='Typing x of "test-user" was interrupted'):
        r.vm().type_credential("test-user", "x")


def test_choose_file_and_clicks() -> None:
    r = MadeUpRunner()
    r.vm().choose_file("~/a.txt", within=2.5)
    r.vm().click(3, 4)
    r.vm().type("abc")
    assert r.inputs == [{"action": "choose_file", "path": "~/a.txt", "ms": 2500}, {"action": "click", "x": 3, "y": 4, "button": "left", "count": 1}, {"action": "type", "text": "abc"}]


def test_a_screenshot_goes_into_the_report() -> None:
    r = MadeUpRunner(NOTES)
    vm, seen = r.vm(), []
    vm._attach = lambda name, data: seen.append((name, data))
    assert vm.screenshot("before") == b"PNG" and vm.screenshot("window.png", of=vm.app("TextEdit").window()) == b"PNG"
    assert seen == [("before.png", b"PNG"), ("window.png", b"PNG")] and r.of("vm.screenshot") == [{}, {"region": rect(10, 10, 20, 20)}]


def test_the_network() -> None:
    r = MadeUpRunner()
    vm = r.vm(network=True)
    n = vm.network
    n.set(preset="3g", loss=5)
    n.set(offline=False)
    n.block("*.example.com", 443, how="drop")
    n.dns("a.example.com", "not_found")
    n.dns("b.example.com", ["10.0.0.1"])
    n.allow("a.example.com")
    n.reset()
    assert r.of("vm.net_set") == [{"preset": "3g", "loss": 5}, {"offline": False}, {"block": [{"host": "*.example.com", "how": "drop", "port": 443}]}, {"dns": [{"name": "a.example.com", "answer": "not_found"}]},
                                  {"dns": [{"name": "b.example.com", "answer": "addresses", "addresses": ["10.0.0.1"]}]}, {"remove": ["a.example.com"]}, {"reset": True}]
    connection = {"id": 1, "proto": "tcp", "address": "10.0.0.1", "port": 443, "began": "2026-12-25T10:11:12.345Z", "seconds": 1.0, "state": "open", "sent": 1, "received": 2}
    r.answer = lambda m, p: Answer({"connections": [connection], "lookups": [], "cursor": "n"}) if m == "vm.net_log" else None
    assert n.connections(to="example.com")[0].state == "open" and n.lookups() == []
    assert r.of("vm.net_log")[-2:] == [{"kind": "connections", "limit": 500, "host": "example.com"}, {"kind": "lookups", "limit": 500}]


def test_versions() -> None:
    v = OSVersion.parse
    assert v("27.3.1") == (27, 3, 1) and v("x") is None and v(None) is None
    old, new = v("13.6"), v("27")
    assert old and new and old < (14,) and new >= (27,) and str(old) == "13.6" and str(OSVersion(27, 3, 1)) == "27.3.1"
