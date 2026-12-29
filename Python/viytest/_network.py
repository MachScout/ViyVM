"""The network of the machine."""
from __future__ import annotations

from typing import TYPE_CHECKING, Any, Dict, List, Optional, Sequence, Union

from ._errors import step
from ._types import NetworkConnection, NetworkLookup

if TYPE_CHECKING:
    from ._vm import VM

__tracebackhide__ = True

PRESETS = ("3g", "edge", "bad-wifi", "slow")
DNS_ANSWERS = ("not_found", "refused", "none")


class Network:
    """Needs ``network=True`` in ``viytest.vm(…)``. All rules go away before the next test."""

    def __init__(self, vm: "VM") -> None:
        self._vm = vm

    @step
    def set(self, *, preset: Optional[str] = None, offline: Optional[bool] = None, delay: Optional[float] = None, loss: Optional[float] = None, down: Optional[int] = None, up: Optional[int] = None) -> None:
        """A slow or bad network, or none.

        ``preset`` is ``"3g"``, ``"edge"``, ``"bad-wifi"`` or ``"slow"``. ``delay`` is in milliseconds each way, ``loss`` in percent of the packets
        each way, ``down`` and ``up`` in kilobits a second, where 0 is no limit. What is not given stays as it is.
        """
        if preset is not None and preset not in PRESETS:
            raise ValueError(f"There is no preset {preset!r}, only {', '.join(PRESETS)}.")
        self._change({k: v for k, v in {"preset": preset, "offline": offline, "delay": delay, "loss": loss, "down": down, "up": up}.items() if v is not None})

    @step
    def block(self, host: str, port: Optional[int] = None, *, how: str = "refuse") -> None:
        """A server that can't be reached: ``api.example.com``, ``*.example.com``, an address or a network such as 10.0.0.0/8.

        With ``how="refuse"`` the application learns it at once, with ``"drop"`` it waits.
        """
        if how not in ("refuse", "drop"):
            raise ValueError(f'how is "refuse" or "drop", not {how!r}.')
        self._change({"block": [{"host": host, "how": how, **({} if port is None else {"port": port})}]})

    @step
    def dns(self, name: str, answer: Union[str, Sequence[str]]) -> None:
        """Another answer of DNS for this name: ``"not_found"``, ``"refused"``, ``"none"``, or a list of addresses."""
        if not isinstance(answer, str):
            self._change({"dns": [{"name": name, "answer": "addresses", "addresses": list(answer)}]})
        elif answer in DNS_ANSWERS:
            self._change({"dns": [{"name": name, "answer": answer}]})
        else:
            raise ValueError(f"The answer is one of {', '.join(DNS_ANSWERS)}, or a list of addresses, not {answer!r}.")

    @step
    def allow(self, *hosts: str) -> None:
        """Takes the rules for these servers and names away."""
        self._change({"remove": list(hosts)})

    @step
    def reset(self) -> None:
        """An ordinary network again."""
        self._change({"reset": True})

    def _change(self, change: Dict[str, Any]) -> None:
        self._vm._mark()
        self._vm._call("vm.net_set", change)

    @step
    def connections(self, to: Optional[str] = None) -> List[NetworkConnection]:
        """The latest connections, of one server or of all."""
        return [NetworkConnection.decode(d) for d in self._log("connections", to)]

    @step
    def lookups(self, of: Optional[str] = None) -> List[NetworkLookup]:
        """The latest questions to DNS."""
        return [NetworkLookup.decode(d) for d in self._log("lookups", of)]

    def _log(self, kind: str, host: Optional[str]) -> List[Any]:
        page: List[Any] = self._vm._call("vm.net_log", {"kind": kind, "limit": 500, **({} if host is None else {"host": host})})[kind]
        return page
