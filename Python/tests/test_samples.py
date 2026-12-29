"""One behavior of ViyTest and viytest: the same cases, and the answers that ViyTest gave. See ``SampleTests.swift``."""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any, Dict, List

import pytest

from made_up import MadeUpRunner
from viytest import SystemChange, VMCondition, VMTestError, _condition, _conditions, _network, _search, _system, _vm
from viytest._element import Element, Found, Place, _covered
from viytest._search import Criteria, One, Several, search
from viytest._text import TextMatch, is_called
from viytest._tree import Tree, labelled, visible_point
from viytest._types import ElementInfo, Ran, Rect, WindowInfo, connection_line, event_line, lookup_line

FOLDER = Path(__file__).parents[2] / "Shared/Samples/viytest"
CASES = json.loads((FOLDER / "cases.json").read_text())
ANSWERS = json.loads((FOLDER / "answers.json").read_text())


def criteria(s: Dict[str, Any]) -> Criteria:
    def text(whole: str, part: str) -> Any:
        return TextMatch(s[whole]) if whole in s else TextMatch(s[part], part=True) if part in s else None

    return Criteria(s.get("role"), s.get("subrole"), s.get("id"), text("name", "containing"), s.get("value"), text("holds", "holds_part"), index=s.get("index"))


def answer(case: Dict[str, Any]) -> Dict[str, Any]:
    looks = []
    for l in case["looks"]:
        app = {"pid": 5, "name": "TextEdit", "bundleID": "com.apple.TextEdit"}
        looks.append({"elements": l["elements"], **({} if l.get("app") is False else {"app": app}), "truncated": l.get("truncated", []), "unresponsive": [app] if l.get("silent") else []})
    runner = MadeUpRunner(*looks)
    runner.windows = case.get("windows", [])
    if "shows" in case:
        shows = iter(case["shows"])
        runner.on_type = lambda text: next(shows)
    vm, root = runner.vm(), case.get("root", "app")

    def place(steps: List[Any]) -> Element:
        return Element(Place(vm, root, "" if root == "screen" else "TextEdit", tuple(map(criteria, steps))))

    e, a = place(case["steps"]), case["then"]
    action, within, out = a["action"], a.get("within", 5), {}
    try:
        if action == "info":
            out["found"] = e.info(within=within).ref
        elif action == "all":
            out["found"] = [i.ref for i in e.all()]
        elif action == "drag":
            e.drag(place(a["to"]), within=within)
        elif action in ("type", "paste"):
            getattr(e, action)(a["text"], append=a.get("append", False), within=within)
        elif action == "set":
            e.set(a["value"], within=within)
        elif action == "expect":
            info = e.expect(**a["expected"], within=within)
            out["found"] = None if info is None else info.ref
        elif action == "never":
            e.never(**a["expected"], during=within)
        else:
            {"click": e.click, "double_click": e.double_click, "right_click": e.right_click, "press": e.press}[action](within=within)
    except VMTestError as error:
        out["error"] = str(error)
    out["calls"] = [[m, p] for m, p in runner.calls if m not in ("vm.elements", "vm.state", "vm.events")]
    return out


@pytest.mark.parametrize("case", CASES["cases"], ids=lambda c: c["name"])
def test_a_case(case: Dict[str, Any]) -> None:
    assert answer(case) == ANSWERS["cases"][case["name"]]


def test_there_is_an_answer_to_every_case() -> None:
    assert {c["name"] for c in CASES["cases"]} == set(ANSWERS["cases"])


@pytest.mark.parametrize("n", range(len(CASES["texts"])))
def test_a_pair_of_texts(n: int) -> None:
    text, word = CASES["texts"][n]
    assert [TextMatch(word).fits(text), TextMatch(word, part=True).fits(text), is_called(text, word)] == ANSWERS["texts"][n], (text, word)


def test_lines() -> None:
    lines = CASES["lines"]
    elements = [ElementInfo.decode(e) for e in lines["elements"]]
    now = {"elements": [e.line for e in elements], "brief": [e.brief for e in elements], "windows": [WindowInfo.decode(w).line for w in lines["windows"]], "events": [event_line(e) for e in lines["events"]],
           "connections": [connection_line(c) for c in lines["connections"]], "lookups": [lookup_line(l) for l in lines["lookups"]]}
    for kind in ANSWERS["lines"]:
        assert now[kind] == ANSWERS["lines"][kind]


@pytest.mark.parametrize("n", range(len(CASES["trees"])))
def test_a_tree(n: int) -> None:
    t = CASES["trees"][n]
    tree, screen, windows = Tree(labelled([ElementInfo.decode(e) for e in t["elements"]])), Rect.decode(t["screen"]), [WindowInfo.decode(w) for w in t["windows"]]
    now = []
    for i, e in enumerate(tree.elements):
        around = tree.around(i)
        p = visible_point(e, around, screen)
        now.append([e.label, None if p is None else list(p), tree.is_hidden_in_menu(i), None if p is None else _covered(Found(e, around), p, windows)])

    def found(c: Criteria) -> Any:
        r = search(tree, [c])
        return r.index if isinstance(r, One) else r.all if isinstance(r, Several) else None

    names = [found(c) for w in t["names"] for c in (Criteria(name=TextMatch(w)), Criteria(name=TextMatch(w, part=True)), Criteria("Row", holds=TextMatch(w, part=True)), Criteria("Window", holds=TextMatch(w)))]
    assert now == ANSWERS["trees"][n]["elements"]
    assert names == ANSWERS["trees"][n]["names"]


def test_words() -> None:
    """ViyTest got a new one? Then viytest has to learn it."""
    words = ANSWERS["words"]
    assert set(_condition.EVENTS) == set(words["events"])
    assert _vm.PERMISSIONS == words["permissions"]
    assert list(_vm.PERMISSION_SYSTEMS) == words["systems"]
    assert set(_network.PRESETS) == set(words["presets"])
    assert {*_network.DNS_ANSWERS, "addresses"} == set(words["dns"])
    assert {role: list(Criteria(role).noun) for role in words["nouns"]} == words["nouns"]
    assert sorted(_search.MARKS) == words["marks"]
    assert list(_system.AREAS) == words["areas"]
    assert list(_conditions.NAMES) == words["conditions"]
    assert list(_conditions.APPEARANCES) == words["appearances"]
    assert list(_conditions.ACCENTS) == words["accents"]
    assert list(_conditions.TEXT_SIZES) == words["text_sizes"]


def told(make: Any) -> Any:
    try:
        return make()
    except ValueError as e:
        return {"error": str(e)}


@pytest.mark.parametrize("n", range(len(CASES["conditions"])))
def test_conditions(n: int) -> None:
    """The names too: a desktop that ViyTest has saved is found by them."""
    calls = {"timeZone": "time_zone", "freeSpace": "free_space", "textCorrections": "text_corrections", "moreContrast": "more_contrast", "lessMotion": "less_motion", "lessTransparency": "less_transparency", "textSize": "text_size"}

    def make() -> Any:
        all_ = []
        for c in CASES["conditions"][n]:
            c = dict(c)
            more = {"everywhere": c.pop("everywhere")} if "everywhere" in c else {}
            (name, value), = c.items()
            all_.append(getattr(VMCondition, calls.get(name, name))(value, **more))
        return {"names": list(map(str, all_)), "change": _conditions.together(all_)}

    assert told(make) == ANSWERS["conditions"][n]


@pytest.mark.parametrize("n", range(len(CASES["languages"])))
def test_the_language_of_one_application(n: int) -> None:
    assert told(lambda: _conditions.language_arguments(*CASES["languages"][n])) == ANSWERS["languages"][n]


def test_lines_of_the_system() -> None:
    assert [_conditions.failure(s) for s in CASES["condition_steps"]] == ANSWERS["condition_steps"]
    assert [SystemChange.decode(c).line for c in CASES["system_changes"]] == ANSWERS["system_changes"]


def test_results_of_commands() -> None:
    all_ = [Ran.decode(r) for r in CASES["results"]]
    assert [[r.status, r.output, r.errors, r.timed_out, r.asked, r.hint] for r in all_] == ANSWERS["results"]
