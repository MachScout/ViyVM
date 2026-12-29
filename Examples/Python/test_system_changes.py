"""What an installation leaves in the system. The same test as in Examples/Tests/Examples/SystemChanges.swift."""
import viytest
from viytest import SystemExpectation

from test_probe import BUNDLE, ID


@viytest.vm(viytest.Image.from_environment("sequoia"))
def test_an_installation_comes_and_goes_as_a_whole(vm: viytest.VM) -> None:
    clean = vm.mark_system()
    vm.install(BUNDLE)
    vm.launch(ID)
    # Its settings and caches may come when it runs for the first time.
    own = [SystemExpectation.any("files", f"*/{ID}*")]
    vm.expect_system(SystemExpectation.added("files", "/Applications/Probe.app"), since=clean, nothing_else=True, allowing=own)
    changes = vm.system_changes(clean)
    assert not changes["daemons"] and not changes["ports"]

    vm.app(ID).kill()
    vm.run(f"rm -rf /Applications/Probe.app ~/Library/{{Preferences,Caches,HTTPStorages,'Saved Application State'}}/{ID}*")
    vm.expect_nothing_left(since=clean)
