"""A Mac with a ViyVM.app that has no virtual machines: its ``viy`` asks this process, and each machine is a socket with a ``MadeUpRunner`` behind it."""
from __future__ import annotations

import json
import shutil
import socket
import struct
import sys
import tempfile
import threading
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

from made_up import NOTES, MadeUpRunner
from viytest import ViyError, __version__
from viytest._host import _VIY

# What this process answers: the exit code, and what to print. For another Mac it goes on with a line for each command, or passes on what the runner says.
_SCRIPT = """#!{python} -IS
import json, os, socket, sys, threading
def ask(words, given=""):
    s = socket.socket(socket.AF_UNIX); s.connect({path!r})
    s.sendall(json.dumps([words, given]).encode() + b"\\n")
    return json.loads(s.makefile().read())
def pump(read, write):
    while True:
        data = read(65536)
        if not data: os._exit(0)
        write(data)
words = sys.argv[1:]
if words == ["test-machine", "far"]:
    for line in iter(sys.stdin.readline, ""):
        code, out, err = ask(["far", *json.loads(line)])
        print(json.dumps({{"error": json.loads(err)["error"]}} if code else {{"value": json.loads(out)}}), flush=True)
    ask(["far", "end"])
elif words[:2] == ["test-machine", "far-runner"]:
    s = socket.socket(socket.AF_UNIX); s.connect(ask(["far", "where", words[2]])[1])
    threading.Thread(target=pump, args=(s.recv, lambda d: os.write(1, d)), daemon=True).start()
    pump(lambda n: os.read(0, n), s.sendall)
else:
    code, out, err = ask(words, sys.stdin.read() if words[:2] == ["test-machine", "ask"] else "")
    sys.stdout.write(out); sys.stderr.write(err); sys.exit(code)
"""
#: What ``viy test-machine ask`` answers, written by the tests of ViyVM itself.
QUESTIONS = [(q["name"], q["ask"], q.get("answer")) for q in json.loads((Path(__file__).parents[2] / "Shared/Samples/viytest/questions.json").read_text())]


def answered(question: Any) -> Any:
    for _, ask, answer in QUESTIONS:
        # viytest leaves out what is null.
        if {k: {p: v for p, v in d.items() if v is not None} for k, d in ask.items()} == {k: {p: v for p, v in d.items() if v is not None} for k, d in question.items()}:
            return answer
    raise AssertionError(f"questions.json has no {json.dumps(question)}")


class MadeUpMachine:
    def __init__(self, mac: "MadeUpMac", name: str, image: str, owner: int, base: str) -> None:
        self.mac, self.name, self.image, self.owner, self.base = mac, name, image, owner, base
        self.path = str(mac.folder / f"{name}.sock")
        self.runner = MadeUpRunner(NOTES)
        self.runner.answer = self._answer
        self.network = self.dead = self.saved = False
        #: What runs in it, by the number of the process.
        self.programs: Dict[int, str] = {100: "/System/Applications/Finder.app/Contents/MacOS/Finder"}
        self._server: Optional[socket.socket] = None
        self._links: List[socket.socket] = []

    def _answer(self, method: str, params: Any) -> Any:
        own = self.mac.answer(self, method, params)
        if own is not None:
            return own
        if method == "vm.record_stop" and self.runner.of("vm.record_start"):
            Path(self.runner.of("vm.record_start")[-1]["path"]).write_bytes(b"FILM")
        if method == "vm.exec" and "command" in params:
            program, *arguments = params["command"]
            if program == "/bin/ps":
                return {"status": 0, "output": "".join(f"{pid:5} {path}\n" for pid, path in self.programs.items()), "errors": ""}
            if program == "/usr/bin/open":
                self.programs[len(self.programs) + 100] = f"/Applications/{arguments[-1]}.app/Contents/MacOS/{arguments[-1]}"
            if program == "/bin/kill":
                for pid in arguments[1:]:
                    self.programs.pop(int(pid), None)
        return None

    def start(self) -> None:
        self._server = s = socket.socket(socket.AF_UNIX)
        s.bind(self.path)
        s.listen()
        threading.Thread(target=self._listen, args=(s,), daemon=True).start()

    def die(self) -> None:
        self.dead = True
        for s in [self._server, *self._links]:
            if s:
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                s.close()
        Path(self.path).unlink(missing_ok=True)

    def _listen(self, server: socket.socket) -> None:
        while not self.dead:
            try:
                link = server.accept()[0]
            except OSError:
                return
            self._links.append(link)
            threading.Thread(target=self._talk, args=(link,), daemon=True).start()

    def _talk(self, link: socket.socket) -> None:
        def send(data: bytes, kind: int = 0) -> None:
            link.sendall(struct.pack(">IB", len(data), kind) + data)

        try:
            f = link.makefile("rb")
            while not self.dead:
                head = f.read(5)
                if len(head) < 5:
                    return
                m = json.loads(f.read(struct.unpack(">IB", head)[0]))
                if m["kind"] == "hello":
                    send(b'{"kind": "welcome", "proto": 1}')
                    continue
                try:
                    r = self.runner.call(m["method"], m["params"])
                    send(json.dumps({"kind": "response", "id": m["id"], "result": r.result}).encode())
                    if r.data is not None:
                        send(struct.pack(">I", r.result["stream"]) + r.data, 1)
                        send(struct.pack(">I", r.result["stream"]), 1)
                except ViyError as e:
                    send(json.dumps({"kind": "response", "id": m["id"], "error": {"code": e.code, "message": e.message}}).encode())
        except (OSError, ValueError):
            pass


class MadeUpMac:
    def __init__(self) -> None:
        # Short, for the path of a socket has at most 104 letters.
        self.folder = Path(tempfile.mkdtemp(prefix="vt"))
        self.app, self.lock = self.folder / "ViyVM.app", self.folder / "tests.lock"
        self.version, self.images = __version__, {"sequoia": "15.6", "golden": "27.0"}
        #: All machines that were ever made, and what became of them.
        self.made: List[MadeUpMachine] = []
        self.commands: List[List[str]] = []
        self.there: Dict[str, MadeUpMachine] = {}
        self.kept: List[str] = []
        self.prepared: Dict[str, List[str]] = {}
        #: Images with a saved desktop, by what they are for.
        self.ready: Dict[str, str] = {}
        #: Whether the screen is locked, and whether tests on the other Mac have the lock.
        self.locked = self.taken = False
        #: What was asked of the other Mac.
        self.far: List[List[str]] = []
        self.questions: Callable[[Any], Any] = answered
        self.most = 0
        #: May answer for a machine, or a command of ``viy``; None leaves it to the usual answers.
        self.answer: Callable[[MadeUpMachine, str, Any], Any] = lambda machine, method, params: None
        self.command: Callable[[List[str]], Any] = lambda words: None
        viy = self.app / _VIY
        viy.parent.mkdir(parents=True)
        path = str(self.folder / "viy.sock")
        viy.write_text(_SCRIPT.format(python=sys.executable, path=path))
        viy.chmod(0o755)
        self._server = socket.socket(socket.AF_UNIX)
        self._server.bind(path)
        self._server.listen(20)
        threading.Thread(target=self._listen, daemon=True).start()

    def close(self) -> None:
        self._server.close()
        for m in self.made:
            m.die()
        shutil.rmtree(self.folder, ignore_errors=True)

    def _listen(self) -> None:
        while True:
            try:
                s = self._server.accept()[0]
            except OSError:
                return
            threading.Thread(target=self._serve, args=(s,), daemon=True).start()

    def _serve(self, s: socket.socket) -> None:
        with s:
            words, given = json.loads(s.makefile().readline())
            try:
                r = self._do(words, given)
                out = [0, r if isinstance(r, str) else json.dumps(r), ""]
            except ViyError as e:
                out = [1, "", json.dumps({"error": {"code": e.code, "message": e.message}})]
            try:
                s.sendall(json.dumps(out).encode())
            except OSError:
                # The command was killed with the tests.
                pass

    def _do(self, words: List[str], given_: str) -> Any:
        if words == ["--version"]:
            return self.version + "\n"
        if words[:2] == ["far", "where"]:
            return self.there[words[2]].path
        if words[0] == "far":
            words = words[1:]
            self.far.append(words)
            if words in (["lock"], ["unlock"], ["end"]):
                return {"ok": not self.taken}
        else:
            assert words.pop() == "--json"
            self.commands.append(words)
        own = self.command(words)
        if own is not None:
            return own
        if words[:2] == ["test-machine", "ask"]:
            return self.questions(json.loads(given_))
        if words[0] == "start" or words[1] == "go-on":
            m = self.there[words[1 if words[0] == "start" else 2]]
            assert m.saved == (words[0] != "start")
            m.network = "--net" in words
            m.start()
            self.most = max(self.most, sum(not o.dead for o in self.there.values()))
            return {}
        verb, *rest = words[1:]
        given = dict(zip(rest[:-1], rest[1:]))
        if verb == "look":
            return {"lock": str(self.lock), "images": [{"name": n, "os": v, "stamp": ["1", "2", "3"]} for n, v in self.images.items()], "running": ["work-1", "work-2"], "locked": self.locked}
        if verb == "sweep":
            return {"said": []}
        if verb == "make":
            m = MadeUpMachine(self, rest[1], rest[0], int(given["--owner"]), given["--base"])
            m.saved = "--saved" in rest
            self.made.append(m)
            self.there[m.name] = m
            return {"socket": m.path}
        if verb == "remove":
            if rest[0] not in self.there:
                raise ViyError("vm_not_found", "x")
            self.there.pop(rest[0]).die()
            return {"ok": True}
        if verb == "keep":
            self.kept.append(rest[0])
            self.there.pop(rest[0]).die()
            return {"ok": True}
        if verb == "discard":
            self.ready = {k: v for k, v in self.ready.items() if v != rest[0]}
            return {"ok": True}
        if verb in ("ready", "save"):
            key = " ".join(w for w in rest if w not in ("--vm", given.get("--vm")))
            if verb == "ready":
                return {"image": self.ready.get(key), "name": "ready-x", "gone": []}
            self.there[given["--vm"]].die()
            self.ready[key] = f"ready-{len(self.ready) + 1}"
            return {"image": self.ready[key], "calm": True}
        mark = [given["--base"], given["--called"], given["--key"]]
        if verb == "prepared":
            old = [n for n, m_ in self.prepared.items() if m_[:2] == mark[:2] and m_ != mark]
            for n in old:
                del self.prepared[n]
            return {"image": next((n for n, m_ in self.prepared.items() if m_ == mark), None), "outdated": old}
        assert verb == "prepare"
        self.there[rest[0]].die()
        self.prepared[rest[1]] = mark
        return {"ok": True}
