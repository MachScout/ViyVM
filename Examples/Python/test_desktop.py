"""TextEdit and the network. The same tests as in TextEdit.swift and Network.swift of Examples/Tests/Examples."""
import random
import re

import pytest
import viytest

#: One machine for the whole file. VIY_TEST_IMAGE names another image.
pytestmark = viytest.vm(viytest.Image.from_environment("sequoia"), network=True)


class TestTextEdit:
    @pytest.fixture
    def edit(self, vm: viytest.VM) -> viytest.App:
        """One empty document, and no panel to open files, which some versions of macOS show first."""
        return vm.launch("TextEdit", arguments=["-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO", "-ApplePersistenceIgnoreState", "YES"])

    def test_saves_text(self, vm: viytest.VM, edit: viytest.App) -> None:
        edit.text_area().first.type("Hello from viytest")
        vm.keys("cmd+s")

        name = f"note-{random.randint(1000, 9999)}"
        edit.text_field(id="saveAsNameTextField").type(name)
        vm.keys("cmd+shift+h")  # the home folder
        edit.button(id="OKButton").click()

        edit.button(id="OKButton").expect(exists=False, within=5)
        edit.window(re.compile(rf"^{name}(\.\w+)?")).expect(exists=True, within=5)
        assert name in vm.run("ls ~").output

    def test_cancel_keeps_the_text(self, vm: viytest.VM, edit: viytest.App) -> None:
        text = edit.text_area().first
        text.type("Not saved")
        text.type(" yet", append=True)
        vm.keys("cmd+s")
        edit.button(id="CancelButton").click()
        edit.button(id="CancelButton").expect(exists=False)
        text.expect(value="Not saved yet")

    def test_any_language_goes_in_through_accessibility(self, edit: viytest.App) -> None:
        edit.text_area().first.set("Grüße, 世界")
        edit.text_area().first.expect(value_containing="世界")


class TestNetwork:
    def test_a_blocked_server_is_reported_at_once(self, vm: viytest.VM) -> None:
        vm.network.block("example.com")
        assert vm.run("curl -sS -m 10 https://example.com").status != 0
        vm.expect(viytest.Condition.lookup("example.com"), within=5)

    def test_rules_of_another_test_are_gone(self, vm: viytest.VM) -> None:
        r = vm.run("curl -sS -m 20 -o /dev/null -w '%{http_code}' https://example.com")
        assert r.output == "200", r.errors
        vm.expect(viytest.Condition.connection("example.com"), within=5)

    def test_an_application_may_be_offline(self, vm: viytest.VM) -> None:
        vm.network.set(offline=True)
        assert vm.run("curl -sS -m 5 https://example.com").status != 0
