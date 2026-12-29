"""An application of our own, built by Examples/build-probe.sh. The same tests as in Examples/Tests/Examples/Probe.swift."""
from pathlib import Path

import pytest
import viytest

ID = "com.machscout.viyvm.probe"
BUNDLE = Path(__file__).parents[1] / ".build/Probe.app"

#: Installed once for all tests; anew only when the application or the image changed.
INSTALLED = viytest.Image.from_environment("sequoia").prepared("probe", lambda vm: vm.install(BUNDLE), inputs=[BUNDLE])


@viytest.vm(INSTALLED, network=True)
class TestProbe:
    """Every part of Probe that matters has an accessibilityIdentifier, so the tests know no titles."""

    @pytest.fixture
    def window(self, vm: viytest.VM) -> viytest.Element:
        return vm.launch(ID).window(id="main")

    def test_saves_what_was_entered(self, vm: viytest.VM, window: viytest.Element) -> None:
        form = window.group(id="form")
        form.button(id="save").expect(enabled=False)
        form.text_field(id="name").type("Olena")
        form.check_box(id="remember").click()
        form.check_box(id="remember").expect(value=1)
        form.button(id="save").click()
        form.element(id="status").expect(value="saved Olena, remembered")
        vm.screenshot("saved", of=window)

    def test_waits_for_what_comes_later(self, window: viytest.Element) -> None:
        window.button(id="later").click()
        window.element(id="status").never(value="saved later", during=1)
        window.element(id="status").expect(value="saved later")

    def test_desktop_is_read_after_the_person_allows(self, vm: viytest.VM, window: viytest.Element) -> None:
        """The question comes from macOS, not from Probe, and its buttons are called otherwise in every version."""
        window.button(id="desktop").click()
        vm.dialog(containing="would like to access files").button("Allow" if vm.os >= (14,) else "OK").click(within=30)
        window.element(id="files").expect(value="read")


@viytest.vm(INSTALLED)
class TestPermissions:
    """Permissions change the whole machine, so these have their own."""

    def expect(self, vm: viytest.VM, element: str, value: str) -> None:
        vm.app(ID).kill()
        vm.launch(ID).element(id=element).expect(value=value)

    @pytest.mark.parametrize("permission, element, no, yes", [
        ("full_disk_access", "disk", "no full disk access", "full disk access"),
        ("accessibility", "accessibility", "not granted", "granted"),
    ])
    def test_permission(self, vm: viytest.VM, permission: str, element: str, no: str, yes: str) -> None:
        self.expect(vm, element, no)
        vm.grant(permission, ID)
        self.expect(vm, element, yes)
        vm.revoke(permission, ID)
        self.expect(vm, element, no)

    @viytest.macos(27)
    def test_only_new_systems_have_the_override(self, vm: viytest.VM) -> None:
        vm.run("open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'")
        vm.app("com.apple.systempreferences").window(id="Main").text("System & App Protection Override").first.expect(exists=True, within=30)
