"""What applications find around them. The same tests as in Examples/Tests/Examples/Conditions.swift."""
import time

import viytest
from viytest import VMCondition


@viytest.vm(viytest.Image.from_environment("sequoia"), conditions=[VMCondition.time_zone("Europe/Kyiv"), VMCondition.time("2027-03-28 02:59:50"), VMCondition.appearance("dark")])
class TestConditions:
    """A machine in Kyiv, ten seconds before its clocks go to summer time. Every test begins at that moment."""

    def test_an_hour_is_left_out(self, vm: viytest.VM) -> None:
        assert vm.run("date +%H:%M").output == "02:59\n"
        time.sleep(12)
        assert vm.run("date +%H:%M").output == "04:00\n"

    def test_one_application_speaks_another_language(self, vm: viytest.VM) -> None:
        edit = vm.launch("com.apple.TextEdit", language="de", region="DE", arguments=["-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO", "-ApplePersistenceIgnoreState", "YES"])
        edit.menu_bar.element("MenuBarItem", name="Ablage").expect(exists=True)

    def test_a_full_disk_is_noticed(self, vm: viytest.VM) -> None:
        vm.conditions.set(VMCondition.free_space(300))
        r = vm.run("dd if=/dev/zero of=$HOME/big bs=1m count=600 2>&1; rm -f $HOME/big", timeout=60)
        assert "No space left" in r.output

    def test_what_another_test_changed_is_gone(self, vm: viytest.VM) -> None:
        now = vm.conditions.current()
        assert now.held_space is None and now.appearance == "dark"
        # macOS 13.6 knows this zone only by its older name.
        assert now.time_zone in ("Europe/Kyiv", "Europe/Kiev")
