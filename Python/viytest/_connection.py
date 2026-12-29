"""The link to the runner of a VM: its socket, and the frames and messages on it. See ``Shared/Sources/ViyProtocol``."""
from __future__ import annotations

import json
import os
import socket
import struct
import subprocess
import threading
from typing import Any, List, Mapping, NamedTuple, Optional, Protocol, Tuple, Union

from ._errors import ViyError
from ._version import __version__

__tracebackhide__ = True

_MAX_JSON, _MAX_CHUNK = 16 << 20, 64 << 10


class Answer(NamedTuple):
    result: Any
    #: What followed the answer as a stream, such as a picture.
    data: Optional[bytes] = None


class Runner(Protocol):
    """Whoever answers for the VM: its runner, or a made-up one in tests of this library."""

    def call(self, method: str, params: Optional[Mapping[str, Any]] = None, timeout: float = 30) -> Answer: ...


class Connection:
    """Calls block and go one at a time. It connects at the first call, and once more after a call that got no answer."""

    def __init__(self, at: Union[str, List[str]], vm: str, purpose: str) -> None:
        """``at`` is the path of its socket, or a command that speaks for a runner on another Mac."""
        self._at, self._vm, self._client = at, vm, f"test-{os.getpid()}-{purpose}"
        self._process: Optional["subprocess.Popen[bytes]"] = None
        self._lock = threading.Lock()
        self._socket: Optional[socket.socket] = None
        self._buffer, self._next = b"", 1

    def call(self, method: str, params: Optional[Mapping[str, Any]] = None, timeout: float = 30) -> Answer:
        with self._lock:
            whole = False
            try:
                s = self._socket or self._connect()
                n, self._next = self._next, self._next + 1
                s.settimeout(timeout)
                self._send({"kind": "request", "id": n, "method": method, "params": params or {}})
                while True:
                    message = self._message()
                    if message.get("kind") == "response" and message.get("id") == n:
                        break
                if message.get("error"):
                    whole = True
                    raise ViyError.decode(message["error"])
                result = message.get("result")
                stream = result.get("stream") if isinstance(result, dict) else None
                data = None if stream is None else self._stream(stream)
                whole = True
                return Answer(result, data)
            except socket.timeout:
                raise ViyError("timeout", "The runner did not answer in time.") from None
            except OSError as e:
                raise ViyError("vm_failed", f"Lost the runner of {self._vm}: {e.strerror or e}.") from None
            finally:
                # The rest of a late answer must not be taken for the next one, also after Ctrl-C.
                if not whole:
                    self.close()

    def close(self) -> None:
        if self._socket:
            self._socket.close()
        self._socket, self._buffer = None, b""
        process, self._process = self._process, None
        if process:
            # It may wait for the other Mac still.
            process.terminate()
            process.wait()

    def _connect(self) -> socket.socket:
        if isinstance(self._at, str):
            self._socket = s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.settimeout(5)
            try:
                s.connect(self._at)
            except (FileNotFoundError, ConnectionRefusedError):
                raise ViyError("vm_not_running", f"{self._vm} is not running any more.") from None
        else:
            self._socket, theirs = socket.socketpair()
            s = self._socket
            with theirs:
                self._process = subprocess.Popen(self._at, stdin=theirs, stdout=theirs, start_new_session=True)
            # ssh may have to connect first.
            s.settimeout(30)
        self._send({"kind": "hello", "proto": 1, "role": "client", "version": __version__, "clientId": self._client, "capabilities": []})
        message = self._message()
        if message.get("error"):
            raise ViyError.decode(message["error"])
        if message.get("kind") != "welcome":
            raise ViyError("internal", "Unexpected answer from the runner.")
        return s

    def _send(self, message: Mapping[str, Any]) -> None:
        assert self._socket
        data = json.dumps(message, ensure_ascii=False).encode()
        if len(data) > _MAX_JSON:
            raise ViyError("bad_request", "This is too long for one request.")
        self._socket.sendall(struct.pack(">IB", len(data), 0) + data)

    def _read(self, count: int) -> bytes:
        assert self._socket
        parts, there = [self._buffer], len(self._buffer)
        while there < count:
            part = self._socket.recv(1 << 18)
            if not part:
                raise ViyError("vm_failed", f"The runner of {self._vm} closed the connection.")
            parts.append(part)
            there += len(part)
        data = b"".join(parts)
        self._buffer = data[count:]
        return data[:count]

    def _frame(self) -> Tuple[int, bytes]:
        length, kind = struct.unpack(">IB", self._read(5))
        if kind > 1 or length > (_MAX_CHUNK + 4 if kind else _MAX_JSON) or (kind and length < 4):
            raise ViyError("internal", "Bad data from the runner.")
        return kind, self._read(length)

    def _message(self) -> Any:
        kind, data = self._frame()
        if kind:
            raise ViyError("internal", "Unexpected data from the runner.")
        return json.loads(data)

    def _stream(self, number: int) -> bytes:
        out = []
        while True:
            kind, data = self._frame()
            if kind != 1 or struct.unpack(">I", data[:4])[0] != number:
                raise ViyError("internal", "Unexpected data from the runner.")
            if len(data) == 4:
                return b"".join(out)
            out.append(data[4:])
