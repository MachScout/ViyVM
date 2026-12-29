"""The socket, the turn of the tests, and the key of a prepared image."""
from __future__ import annotations

import fcntl
import json
import os
import socket
import struct
import threading
import time
from pathlib import Path
from typing import Any, Iterator, List

import pytest

from made_up_mac import MadeUpMac
from viytest import ViyError, VMTestError, __version__, _errors
from viytest._connection import Answer, Connection
from viytest._host import Host, TestLock
from viytest._machine import prepared_key


@pytest.fixture
def machine(mac: MadeUpMac) -> Iterator[Any]:
    from made_up_mac import MadeUpMachine

    m = MadeUpMachine(mac, "test-x", "sequoia", os.getpid(), "sequoia")
    m.start()
    yield m
    m.die()


def test_calls_streams_and_errors(machine: Any) -> None:
    c = Connection(machine.path, "test-x", "steps")
    assert c.call("vm.state").result["state"] == "guest_ready"
    big = os.urandom(200_000)

    def answer(method: str, params: Any) -> Any:
        if method == "vm.screenshot":
            return Answer({"stream": 7}, big[:60_000])
        if method == "bad":
            raise ViyError("bad_request", "Unknown method.")
        return {"text": "é世界" * 100_000} if method == "long" else None

    machine.runner.answer = answer
    assert c.call("vm.screenshot").data == big[:60_000]
    with pytest.raises(ViyError, match="bad_request: Unknown method."):
        c.call("bad")
    assert c.call("long").result["text"] == "é世界" * 100_000 and len(machine._links) == 1


def test_a_late_answer_is_not_taken_for_the_next(machine: Any) -> None:
    c = Connection(machine.path, "test-x", "steps")

    def slow(method: str, params: Any) -> Any:
        if method == "slow":
            time.sleep(0.3)
            return {"late": True}
        return {"own": method}

    machine.runner.answer = slow
    with pytest.raises(ViyError) as e:
        c.call("slow", timeout=0.05)
    assert e.value.code == "timeout" and c.call("next").result == {"own": "next"}


def test_a_runner_that_went_away(machine: Any) -> None:
    c = Connection(machine.path, "test-x", "steps")
    c.call("vm.state")
    machine.die()
    with pytest.raises(ViyError) as e:
        c.call("vm.state")
    assert e.value.code == "vm_failed"
    with pytest.raises(ViyError, match="vm_not_running: test-x is not running any more."):
        c.call("vm.state")


def test_a_runner_of_another_version_is_told(tmp_path: Path, mac: MadeUpMac) -> None:
    path = str(mac.folder / "old.sock")
    s = socket.socket(socket.AF_UNIX)
    s.bind(path)
    s.listen()

    def refuse() -> None:
        link = s.accept()[0]
        data = json.dumps({"kind": "welcome", "proto": 1, "error": {"code": "proto_mismatch", "message": "Another protocol.", "hint": "Update."}}).encode()
        link.recv(1000)
        link.sendall(struct.pack(">IB", len(data), 0) + data)
        link.close()

    threading.Thread(target=refuse, daemon=True).start()
    with pytest.raises(ViyError, match="Another protocol. .Update.."):
        Connection(path, "test-x", "steps").call("vm.state")
    s.close()


def test_the_turn_of_the_tests(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("PYTEST_XDIST_TESTRUNUID", raising=False)
    path = tmp_path / "run/tests.lock"
    first = TestLock.take(path, 0)
    with pytest.raises(VMTestError, match="^Other tests did not free the test VM in 0 s. VIY_TEST_WAIT sets how long to wait.$"):
        TestLock.take(path, 0)
    first.release()
    TestLock.take(path, 0).release()


def test_a_worker_waits_while_another_gets_on(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("PYTEST_XDIST_TESTRUNUID", "run-1")
    path = tmp_path / "tests.lock"
    first, began, got = TestLock.take(path, 0), time.monotonic(), []
    waiting = threading.Thread(target=lambda: got.append(TestLock.take(path, 1)))
    waiting.start()
    for _ in range(4):
        time.sleep(0.6)
        first.touch()
    assert not got and waiting.is_alive()
    first.release()
    waiting.join(5)
    assert got and time.monotonic() - began > 2
    with pytest.raises(VMTestError, match="--dist loadscope"):
        TestLock.take(path, 0)
    got[0].release()


def test_the_key_of_a_prepared_image(tmp_path: Path) -> None:
    disk, app = ["1", "2", "3"], tmp_path / "My.app"
    (app / "Contents").mkdir(parents=True)
    (app / "Contents/x").write_text("a")

    def key(name: str = "n", version: int = 1) -> str:
        return prepared_key("sequoia", disk, name, [app], version)

    first = key()
    assert key() == first and len({first, key("m"), key(version=2)}) == 3
    (app / "Contents/x").write_text("b")
    second = key()
    (app / "Contents/x").chmod(0o755)
    third = key()
    (app / "Contents/y").symlink_to("x")
    assert len({first, second, third, key()}) == 4
    disk[0] = "2"
    assert key() != third
    with pytest.raises(VMTestError, match="No.app is not there. Build the application before the tests."):
        prepared_key("sequoia", disk, "n", [tmp_path / "No.app"], 1)


def test_a_folder_that_macos_keeps_closed(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """While macOS asks at the screen ``viy`` waits, and whoever looks at the tests has to know that already then."""
    viy, answer = tmp_path / "viy", tmp_path / "answer"
    told: List[str] = []
    viy.write_text("""#!/bin/sh
echo "/Volumes/D/VMs does not open. Somebody has to allow it there. viy waits for that." >&2
n=0; until [ -e "$(dirname "$0")/answer" ]; do n=$((n + 1)); [ $n -gt 200 ] && exit 3; sleep 0.05; done
if grep -q yes "$(dirname "$0")/answer"; then echo '{"images": []}'; else echo '{"error": {"code": "folder_closed", "message": "macOS does not let it."}}' >&2; exit 1; fi
""")
    viy.chmod(0o755)

    def person(says: str) -> None:
        answer.unlink(missing_ok=True)
        monkeypatch.setattr(_errors, "news", lambda text: (told.append(text), answer.write_text(says)))

    person("yes")
    assert Host(viy, 300).images() == [] and len(told) == 1 and told[0].endswith("Somebody has to allow it there. viy waits for that.")
    person("no")
    with pytest.raises(ViyError, match="macOS does not let it.") as e:
        Host(viy, 300).images()
    assert e.value.code == "folder_closed" and len(told) == 2


def test_where_viyvm_is(mac: MadeUpMac, tmp_path: Path) -> None:
    found = Host.find({"VIY_APP": str(mac.app), "VIY_TEST_WAIT": "7"})
    assert found.patience == 7 and [i.name for i in found.images()] == ["sequoia", "golden"]
    mac.version = __version__.rsplit(".", 1)[0] + ".99"
    assert Host.find({"VIY_APP": str(mac.app)}).patience == 300
    with pytest.raises(VMTestError, match="is not ViyVM.app"):
        Host.find({"VIY_APP": str(tmp_path)})
