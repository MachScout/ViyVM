"""The part that pytest loads by itself: the fixture ``vm``, the turns of the tests, and the report of a failed one."""
from __future__ import annotations

import os
import sys
import types
from pathlib import Path
from typing import Any, Dict, Generator, List, Optional, Tuple

import pytest

from . import _errors
from ._connection import Connection
from ._errors import ViyError, VMTestError, say, told
from ._host import Host
from ._machine import Machine, MachineSpec
from ._report import Folder, Report
from ._vm import VM

__tracebackhide__ = True


class Share:
    """Stands for the tests that share a machine."""

    def __init__(self, spec: MachineSpec) -> None:
        self.spec = spec
        self.has_failed = False
        #: Why there is no machine. The tests after the first one don't wait for it once more.
        self.broken: Optional[Exception] = None


class Turn:
    """One test on its machine."""

    def __init__(self, share: Share, machine: Machine, report: Report, folder: Folder) -> None:
        self.share, self.machine, self.report, self.folder = share, machine, report, folder
        self.failed = False


class Stage:
    """There is one machine at a time. It stays while the next test wants the same one."""

    def __init__(self) -> None:
        self._shares: Dict[Tuple[Any, ...], Share] = {}
        self._live: Optional[Tuple[Share, Machine]] = None
        self._host: Optional[Host] = None

    @property
    def host(self) -> Host:
        self._host = self._host or Host.here()
        return self._host

    def share(self, item: pytest.Item) -> Optional[Share]:
        found = _spec(item)
        if found is None:
            return None
        # Tests with parameters are one function, with one machine.
        node, spec = found
        key = (id(item.parent), getattr(item, "originalname", item.name), id(spec)) if node is item else (id(node), id(spec))
        return self._shares.setdefault(key, Share(spec))

    def machine(self, share: Share) -> Machine:
        if self._live:
            of, old = self._live
            use = of is share and share.spec.fresh != "each_test"
            if use and not old.answers():
                say(f"{old.vm.name} does not answer, taking a new VM")
                use = False
            if use:
                try:
                    old.tidy(share.spec.between)
                except Exception as e:
                    say(f"{old.vm.name} could not be tidied up after the test, taking a new VM: {e}")
                    use = False
            if use:
                return old
            self.end()
        if share.broken:
            raise share.broken
        try:
            self._live = share, Machine.start(share.spec, self.host)
        except Exception as e:
            share.broken = e
            raise
        return self._live[1]

    def end(self, remove: bool = True) -> None:
        live, self._live = self._live, None
        if live:
            try:
                if remove:
                    live[1].remove()
            finally:
                live[1].lock.release()

    def after(self, share: Optional[Share], next_: Optional[Share]) -> None:
        """A test is over, whether it had the machine or not."""
        if self._live and self._live[0] is not next_:
            self.end()


_stage = pytest.StashKey[Stage]()
_turn = pytest.StashKey[Turn]()


def _spec(item: pytest.Item) -> Optional[Tuple[Any, MachineSpec]]:
    """The innermost ``viytest.vm(…)``, and what it stands on."""
    found: Optional[Tuple[Any, MachineSpec]] = None
    for node, mark in item.iter_markers_with_node("vm"):
        if found and node is not found[0]:
            break
        if len(mark.args) != 1 or not isinstance(mark.args[0], MachineSpec):
            raise pytest.UsageError(f'{item.nodeid}: the mark vm is made with viytest.vm("image", …).')
        # Of a class and those that it inherits from its own comes last.
        found = node, mark.args[0]
    return found


def pytest_configure(config: pytest.Config) -> None:
    config.addinivalue_line("markers", "vm(image): the machine of these tests; made with viytest.vm(…).")
    config.addinivalue_line("markers", "macos(at_least, at_most): only for these versions of macOS; made with viytest.macos(…).")
    config.stash[_stage] = Stage()

    def news(text: str) -> None:
        # Seen at once, although pytest keeps back what a test writes.
        capture = config.pluginmanager.getplugin("capturemanager")
        if capture:
            with capture.global_and_fixture_disabled():
                print(f"\n{text}", file=sys.stderr, flush=True)
        else:
            print(text, file=sys.stderr, flush=True)

    _errors.news = news


def pytest_unconfigure(config: pytest.Config) -> None:
    _errors.news = _errors._to_stderr


def pytest_sessionfinish(session: pytest.Session) -> None:
    # After -x and Ctrl-C the last test did not know that it was the last.
    session.config.stash[_stage].end()


@pytest.hookimpl(tryfirst=True)
def pytest_runtest_setup(item: pytest.Item) -> None:
    for mark in item.iter_markers("macos"):
        found = _spec(item)
        if not found:
            pytest.fail("viytest.macos(…) needs viytest.vm(…) on the same test, class or file.", pytrace=False)
        try:
            major = found[1].image.os(item.config.stash[_stage].host).major
        except (ViyError, VMTestError) as e:
            pytest.fail(told(e) if isinstance(e, ViyError) else str(e), pytrace=False)
        at_least, at_most = mark.args
        if major < at_least or (at_most is not None and major > at_most):
            pytest.skip(f"not for this version of macOS ({major})")


@pytest.fixture
def vm(request: pytest.FixtureRequest, tmp_path_factory: pytest.TempPathFactory) -> Generator[VM, None, None]:
    """The machine that ``viytest.vm(…)`` gave to this test."""
    item = request.node
    share = item.config.stash[_stage].share(item)
    if share is None:
        pytest.fail("The fixture vm needs viytest.vm(…) on the test, its class or its file.", pytrace=False)
    try:
        machine = item.config.stash[_stage].machine(share)
    except (ViyError, VMTestError) as e:
        if _is_ours(e.__traceback__):
            pytest.fail(f"The VM is not ready for the test. {told(e) if isinstance(e, ViyError) else e}", pytrace=False)
        # A step of the person who wrote the test did not work, and has a line of its own.
        raise
    wanted = os.environ.get("VIY_TEST_REPORT")
    root = Path(wanted).expanduser().absolute() if wanted else tmp_path_factory.getbasetemp() / "viytest"
    folder = Folder(root, item.nodeid)

    def add(name: str, data: bytes) -> None:
        file = folder.add(name, data)
        if wanted:
            item.user_properties.append(("attachment", str(file.relative_to(root))))

    report = Report(machine.vm, Connection(machine.at, machine.vm.name, "report"), share.spec.record, add)
    item.stash[_turn] = Turn(share, machine, report, folder)
    machine.vm._attach = add
    report.begin()
    yield machine.vm
    report.end_film()


def _is_ours(tb: Optional[types.TracebackType]) -> bool:
    """Whether no line of a test took part in it."""
    here = str(Path(__file__).parent) + os.sep
    while tb:
        if not tb.tb_frame.f_code.co_filename.startswith(here):
            return False
        tb = tb.tb_next
    return True


@pytest.hookimpl(hookwrapper=True, tryfirst=True)
def pytest_runtest_makereport(item: pytest.Item, call: pytest.CallInfo[None]) -> Generator[None, Any, None]:
    """Outermost, so that it knows of xfail too. The files are read here, while everything is as it was when the test failed."""
    outcome = yield
    report, turn = outcome.get_result(), item.stash.get(_turn, None)
    if turn is None:
        return
    before = len(item.user_properties)
    if report.failed and not turn.failed:
        turn.failed = True
        turn.report.failed()
        if turn.folder.files:
            report.sections.append(("ViyVM", "How it was then:\n" + "\n".join(f"  {f}" for f in turn.folder.files)))
    if call.when == "teardown" and turn.failed and turn.share.spec.keep_on_failure and not turn.share.has_failed:
        _keep(item, turn)
    # The report was made before the files.
    report.user_properties += item.user_properties[before:]


def _keep(item: pytest.Item, turn: Turn) -> None:
    name, there = turn.machine.vm.name, turn.machine.host.there
    turn.share.has_failed = True
    try:
        turn.machine.keep()
    except Exception as e:
        say(f"the state of {name} was not saved: {e}")
        return item.config.stash[_stage].end()
    item.config.stash[_stage].end(remove=False)
    assert turn.machine.vm._attach
    turn.machine.vm._attach("machine.txt", f"The VM was saved at the failure.\nGo on from there: viy start {name}{there}\nDelete it: viy delete {name}{there}\n".encode())
    say(f"{name} was saved at the failure: viy start {name}{there}")


@pytest.hookimpl(hookwrapper=True)
def pytest_runtest_protocol(item: pytest.Item, nextitem: Optional[pytest.Item]) -> Generator[None, Any, None]:
    outcome = yield
    stage, turn = item.config.stash[_stage], item.stash.get(_turn, None)
    if outcome.excinfo is None:
        if turn and turn.failed and turn.share.spec.fresh == "after_failure":
            stage.end()
        stage.after(stage.share(item), stage.share(nextitem) if nextitem else None)
    if turn:
        turn.machine.vm._attach = None
        del item.stash[_turn]
