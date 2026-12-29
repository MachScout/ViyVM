from __future__ import annotations

from importlib.metadata import distributions
from pathlib import Path
from typing import Any, Callable, Iterator

import pytest

from made_up_mac import MadeUpMac

#: As a person has it the plugin comes by itself; here it may not be installed.
_INSTALLED = any(e.value == "viytest.plugin" for d in distributions() for e in d.entry_points)


@pytest.fixture
def mac(monkeypatch: pytest.MonkeyPatch) -> Iterator[MadeUpMac]:
    m = MadeUpMac()
    for name in ("VIY_MAC", "VIY_TEST_IMAGE", "VIY_TEST_REPORT", "PYTEST_XDIST_TESTRUNUID", "PYTEST_XDIST_WORKER", "PYTEST_ADDOPTS"):
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("VIY_APP", str(m.app))
    monkeypatch.setenv("VIY_TEST_WAIT", "20")
    monkeypatch.setenv("PYTHONPATH", str(Path(__file__).parents[1]))
    yield m
    m.close()


@pytest.fixture
def run(mac: MadeUpMac, pytester: pytest.Pytester) -> Callable[..., Any]:
    """Runs the text of a test file on that Mac, as a person would; with ``apart`` in a process of its own."""

    def go(text: str, *arguments: str, apart: bool = False) -> Any:
        pytester.makepyfile(test_app="import pytest\nimport viytest\n" + text)
        plugin = [] if _INSTALLED else ["-p", "viytest.plugin"]
        return (pytester.runpytest_subprocess if apart else pytester.runpytest_inprocess)(*plugin, *arguments)

    return go
