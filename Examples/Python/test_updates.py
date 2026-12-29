"""Versions of Probe, built by ``Examples/build-probe.sh --releases``. The same tests as in Examples/Tests/Examples/AppUpdates.swift."""
import os
from pathlib import Path

import pytest
import viytest

ID = "com.machscout.viyvm.probe"
BUILT = Path(__file__).parents[1] / ".build"
#: 1.0 in a .zip, 1.5 in a .dmg, 1.9 in a .pkg.
OLDER = viytest.AppVersions(BUILT / "releases") if (BUILT / "releases").exists() else []
NEW, PACKAGE = BUILT / "new/Probe.app", BUILT / "new/Probe-2.0.pkg"
#: Signed otherwise, and it forgets a setting.
BAD = BUILT / "new/bad/Probe.app"
#: Any application with Sparkle 2, in English: two files, and ``sparkle:edSignature`` of the second.
SPARKLE = [os.environ.get(f"SPARKLE_{k}") for k in ("OLD", "NEW", "SIGNATURE")]


def notes(vm: viytest.VM) -> viytest.Element:
    return vm.launch(ID, arguments=["--notes"]).window(id="notes")


def use(vm: viytest.VM, version: str) -> None:
    """Uses a version as a person does: one setting and one document."""
    window = notes(vm)
    window.element(id="version").expect(value=version)
    window.check_box(id="sounds").click()
    window.text_field(id="note").type("Written long ago")
    window.button(id="save").click()
    window.element(id="saved").expect(value="saved")


@viytest.vm(viytest.Image.from_environment("sequoia"), fresh="each_test")
class TestAppUpdates:
    """Each test begins on a machine where Probe has never been."""

    @pytest.fixture
    def oldest(self) -> viytest.AppVersion:
        if not OLDER:
            pytest.skip("Examples/build-probe.sh --releases builds the versions")
        return OLDER[0]

    @pytest.mark.parametrize("old", OLDER[-3:])
    def test_settings_and_documents_stay(self, vm: viytest.VM, old: viytest.AppVersion) -> None:
        vm.install(old)
        use(vm, old.version)

        update = vm.update(old, NEW, keeping=["~/probe-note.txt"])
        assert update.version == "2.0" and update.keeps_permissions

        window = notes(vm)
        window.element(id="version").expect(value="2.0")
        window.check_box(id="sounds").expect(value=True)
        window.text_field(id="note").expect(value="Written long ago")
        update.expect_data_kept()
        update.expect_nothing_old()

    def test_a_package_updates_too(self, vm: viytest.VM, oldest: viytest.AppVersion) -> None:
        old = OLDER[-1]
        vm.install(old)
        use(vm, old.version)
        update = vm.update(old, PACKAGE, keeping=["~/probe-note.txt"])
        assert update.version == "2.0"
        # An installer does not quit the old version, and starting the application would only bring that one to the front.
        assert len(update.old_parts()) == 1
        update.app.kill()
        notes(vm).element(id="version").expect(value="2.0")
        update.expect_data_kept()
        update.expect_nothing_old()

    def test_permissions_stay(self, vm: viytest.VM, oldest: viytest.AppVersion) -> None:
        """The permission is given to the old version, and the new one is asked whether it has it."""
        vm.install(oldest)
        vm.grant("full_disk_access", ID)
        vm.launch(ID).element(id="disk").expect(value="full disk access")
        assert vm.update(oldest, NEW).keeps_permissions
        vm.launch(ID).element(id="disk").expect(value="full disk access")

    def test_a_bad_update_is_seen(self, vm: viytest.VM, oldest: viytest.AppVersion) -> None:
        """The library says beforehand what the application then finds."""
        vm.install(oldest)
        vm.grant("full_disk_access", ID)
        use(vm, oldest.version)
        update = vm.update(oldest, BAD)
        assert not update.keeps_permissions
        vm.launch(ID).element(id="disk").expect(value="no full disk access")

        vm.app(ID).kill()
        notes(vm).check_box(id="sounds").expect(value=False)
        assert "the setting sounds is gone" in map(str, update.changes())
        with pytest.raises(viytest.VMTestError):
            update.expect_data_kept()

    def test_the_old_one_that_runs_on_is_seen(self, vm: viytest.VM, oldest: viytest.AppVersion) -> None:
        vm.install(oldest)
        notes(vm)
        update = vm.update(oldest, NEW, by="replacing_while_running")
        assert len(update.old_parts()) == 1
        update.app.kill()
        update.expect_nothing_old()

    @pytest.mark.skipif(not all(SPARKLE), reason="SPARKLE_OLD, SPARKLE_NEW and SPARKLE_SIGNATURE are not set")
    def test_updates_itself_with_sparkle(self, vm: viytest.VM) -> None:
        old, new, signature = str(SPARKLE[0]), str(SPARKLE[1]), str(SPARKLE[2])
        before, after = viytest.AppVersion(old), viytest.AppVersion(new)

        def steps(app: viytest.App) -> None:
            app.menu_bar.menu_item(containing="Check for Updates").press()
            app.button("Install Update").click(within=60)
            app.button("Install and Relaunch").click(within=120)

        vm.install(before)
        update = vm.update(before, after, by=viytest.Sparkle(signature, steps))
        assert update.version == after.version and update.keeps_permissions
        update.app.expect(running=True, within=60)
        update.expect_nothing_old(within=60)
