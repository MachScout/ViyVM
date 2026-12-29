"""UI tests without AI: the test runs on this Mac, the application under test in a macOS VM of ViyVM.

The guide is docs/guide/python-tests.md in https://github.com/MachScout/ViyVM.
"""
from __future__ import annotations

from ._condition import Condition
from ._conditions import Conditions, ConditionState, VMCondition
from ._element import App, Element
from ._errors import ViyError, VMTestError
from ._machine import Image
from ._marks import macos, vm
from ._network import Network
from ._system import SystemChange, SystemChanges, SystemExpectation, SystemMark
from ._types import AppInfo, ElementInfo, NetworkConnection, NetworkLookup, OSVersion, Ran, Rect, WindowInfo
from ._update import AppUpdate, DataChange, Sparkle
from ._version import __version__
from ._versions import AppVersion, AppVersions
from ._vm import VM

__tracebackhide__ = True

__all__ = ["App", "AppInfo", "AppUpdate", "AppVersion", "AppVersions", "Condition", "ConditionState", "Conditions", "DataChange", "Element", "ElementInfo", "Image", "Network", "NetworkConnection",
           "NetworkLookup", "OSVersion", "Ran", "Rect", "Sparkle", "SystemChange", "SystemChanges", "SystemExpectation", "SystemMark", "VM", "VMCondition", "VMTestError", "ViyError", "WindowInfo", "__version__", "macos", "vm"]
