"""Machines that don't wait for macOS to boot. The same tests as in Examples/Tests/Examples/SavedStart.swift."""
import time

import pytest
import viytest

from test_probe import ID, INSTALLED


@viytest.vm(INSTALLED, fresh="each_test", network=True, start="saved")
class TestSavedStart:
    """Every test gets a new machine, with Probe installed. The first run saves the desktop, which takes about a minute; the output says how long
    each machine took."""

    @pytest.mark.parametrize("round_", [1, 2, 3])
    def test_begins_clean(self, vm: viytest.VM, round_: int) -> None:
        """What one test leaves behind, the next one does not find."""
        assert vm.run("test -e ~/left-behind").status != 0
        vm.run("touch ~/left-behind")
        vm.launch(ID).window(id="main").group(id="form").text_field(id="name").type(f"Round {round_}")

    def test_lives_today(self, vm: viytest.VM) -> None:
        """The desktop may have been saved days ago; the machine has the time of today and a network."""
        assert abs(time.time() - float(vm.run("date +%s").output)) < 3
        assert vm.run("curl -sS -m 20 -o /dev/null https://example.com").status == 0
