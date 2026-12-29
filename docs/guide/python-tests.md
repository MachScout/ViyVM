# UI tests in Python

`viytest` is a library for pytest, the sister of [`ViyTest`](ui-tests.md) for Swift. The tests are ordinary Python: they run on this Mac,
and only the application under test is in the VM. No model takes part, so a run costs nothing and does the same every time.

```python
import viytest

@viytest.vm("sequoia")
class TestMyApp:
    def test_saves(self, vm):
        vm.install("build/MyApp.app")
        window = vm.launch("com.example.app").window(id="main")
        window.text_field(id="name").type("Alice")
        window.button(id="save").click()
        window.element(id="status").expect(value="saved")
```

## Installation

It needs Python 3.9, the one that comes with Xcode, or a newer one, and pytest 7 or newer. `ViyVM.app` has to be installed, and the image
needs Accessibility (`viy image build … --accessibility`). Take the library of the same version as the application; only the last number
may differ. From the repository, with the version in place of `<version>`:

```bash
python3 -m venv .venv
```

```bash
.venv/bin/pip install "viytest @ git+https://github.com/MachScout/ViyVM.git@<version>#subdirectory=Python"
```

or from a copy of it: `.venv/bin/pip install <path>/ViyVM/Python`. pytest finds the library by itself; there is nothing to write into
`conftest.py`. Run the tests with `.venv/bin/pytest`.

## What it does

- **The machine.** `@viytest.vm("image")` over a class gives one new copy of the image to all tests inside, and
  `pytestmark = viytest.vm("image")` at the head of a file does it for the whole file; over a function, a copy for it alone. The innermost
  one counts. A test gets the machine from the fixture `vm`. Tests go one after another, and between them the applications they opened are
  ended, and the network rules and conditions they changed are taken away. Files and settings stay: `between=` takes a function for them.
  `fresh="each_test"` and `fresh="after_failure"` give new machines more often. The machine is deleted at the end, also after `-x` and Ctrl-C, and switches itself
  off when the process of the tests is killed.
- **What to look for.** `button(id="save")` finds by `accessibilityIdentifier`; also by name, `button("Save")`, by a part of the name,
  `button(containing="save")`, by a regular expression, `button(re.compile("^Save"))`, by place (`.first`, `[1]`), by the text of its row,
  `row("curl").button("Delete")`, or by any condition: `element("Button", where=lambda e: e.is_enabled and e.name == "OK")`. More than one
  match is an error, not a guess.
- **Waiting.** There are no pauses to write. An action waits until its element is there, enabled, still, and not covered; `expect` waits
  until it is so, `never` watches that it does not happen. `within=` changes the 10 seconds; time in which the application does not answer
  at all is not counted, up to 30 seconds a step.
- **Expectations.** `expect(value="saved")`, `value_containing=`, `enabled=`, `focused=`, `selected=`, `exists=True`, and `exists=False` until
  it is gone. Several at once have to be true together. `never(value="failed", during=2)`. Of an application `expect(running=False)` and
  `expect(active=True)`; of the whole machine `vm.expect(viytest.Condition.window("Welcome", of="Finder"))`, and the same with `app`, `event`,
  `text`, `connection` and `lookup`.
- **Mouse and keyboard.** `click`, `double_click`, `right_click`, `drag`, `type`, `paste`; `press` and `set` go through Accessibility. For what
  has no element there are `vm.keys("cmd+s")`, `vm.click(x, y)`, and `vm.type` and `vm.paste`, which enter a text where the focus is.
- **Files and commands.** `vm.copy_to_vm`, `vm.copy_from_vm`, and `vm.run("ls ~")`, which gives `status`, `output` and `errors`. A list
  instead of a text is a program with its arguments, and `as_root=True` runs either as root. `vm.expect_run("cat ~/note.txt",
  output="Hello")` runs a line until it writes that, and `status=1` until it ends so: for what the screen does not show.
  `vm.choose_file("~/notes.txt")` gives the open or save panel on the screen a file by its path and confirms.
- **Prepared images.** `viytest.Image("sequoia").prepared("my-app", install, inputs=[app])` calls `install(vm)` once and keeps the result; anew
  when the image or the inputs changed. If only the steps changed, raise `version=`. ViyTest and viytest keep their prepared images apart.
- **Permissions.** `vm.grant("full_disk_access", bundle_id)`, `"accessibility"`, `"system_extension"` and `"network_filter"`, and `vm.revoke`, do
  the same as [`viy grant`](permissions.md).
- **Differences between versions.** `if vm.os >= (27,):` for a step, `@viytest.macos(27)` or `@viytest.macos(13, 15)` for a whole test, which is
  skipped on others without starting a machine.
- **Passwords.** `field.type_credential("onedrive", "password")` types from the Keychain; the test never has the value. See
  [accounts](accounts.md).
- **Network.** With `viytest.vm(…, network=True)`: `vm.network.block("example.com")`, `.dns(…)`, `.set(preset="3g")`, `.set(offline=True)`,
  `.connections()`, `.lookups()`. See [network](network.md).
- **A saved desktop.** With `start="saved"` a machine goes on from a desktop in about 10 seconds instead of booting, so
  `fresh="each_test"` costs little. See [below](#a-saved-desktop).
- **Conditions.** Language, time, free space, appearance: `conditions=[…]` for a machine, `vm.conditions` in a test. See
  [below](#conditions).
- **Changes in the system.** What an installer put where, and whether a removal took it away again. See [below](#changes-in-the-system).
- **Updates.** Versions of the application from a folder, `vm.update`, and what became of settings, documents and permissions. See
  [below](#updates).

### A saved desktop

```python
@viytest.vm("sequoia", fresh="each_test", start="saved")
class TestMyApp: ...
```

The first run saves the desktop, which takes one to three minutes, and keeps it as an image `ready-sequoia-…`. The guide about
[starting from a saved desktop](saved-start.md) says when it is made anew, when a machine boots instead, and what such machines have in
common. All of it holds here too; the output says `viytest: booting instead of going on from a saved desktop` and why. ViyTest and viytest
use the same ready image when the image, `network` and `conditions` are the same, and nothing was prepared.

### Conditions

```python
from viytest import VMCondition

@viytest.vm("sequoia", conditions=[VMCondition.language("uk"), VMCondition.time("2027-03-28 02:59:50"), VMCondition.time_zone("Europe/Kyiv")])
class TestInKyiv:
    def test_a_full_disk(self, vm):
        vm.conditions.set(VMCondition.free_space(300))  # megabytes; the next test has the usual space again
        …
```

There are `language`, `region`, `time_zone`, `time`, `free_space`, `appearance`, `accent`, `text_corrections`, `more_contrast`, `less_motion`,
`less_transparency` and `text_size`. `language("uk", everywhere=True)` restarts macOS, so that Finder has it too. `vm.conditions.reset()` makes
it again as `viytest.vm(…)` did, and `vm.conditions.current()` tells how it is now; what could not be read is `None`, and `unknown` says why.
For one application there is `vm.launch("com.example.app", language="uk", region="UA")`, which changes nothing else. What each one does in
which version of macOS is in [conditions](conditions.md).

### Changes in the system

```python
from viytest import SystemExpectation

clean = vm.mark_system()
…  # install
vm.expect_system(SystemExpectation.added("files", "/Applications/MyApp.app"), SystemExpectation.added("daemons", "com.example.*"),
                 since=clean, nothing_else=True, allowing=[SystemExpectation.any("files", "/Library/Logs/*")])
…  # remove
vm.expect_nothing_left(since=clean)
```

There are `added`, `removed`, `changed` and `any`; `*` stands for anything, and a folder means everything in it too. Both steps wait up to
30 seconds. `vm.system_changes(clean)` gives everything to look through: `changes["daemons"]`, `.changes`, `.unknown`, `.remarks`. What the
areas are and what is not seen is in [changes in the system](system-changes.md). An area that could not be read ends the test, except
`unknown=("permissions",)`.

### Updates

```python
RELEASES = viytest.AppVersions("releases")

@viytest.vm("sequoia", fresh="each_test")
@pytest.mark.parametrize("old", RELEASES.last(3))
def test_updates(vm, old):
    vm.install(old)
    …  # use it, save a document as ~/report.txt
    update = vm.update(old, "build/MyApp.app", keeping=["~/report.txt"])
    assert update.version == "2.0" and update.keeps_permissions
    …  # start and use the new one
    update.expect_data_kept()
    update.expect_nothing_old()
```

pytest names such a test `test_updates[MyApp 1.9]`. `by=` is `"replacing"`, `"replacing_while_running"`, `"installer"` or
`viytest.Sparkle(signature, steps)`, where `steps` is a function that gets the application and presses its buttons. Afterwards there are
`changes()`, `old_parts()`, and `permissions_lost` with the reason; `expect_data_kept(allowing=["theme"])` lets a setting change. The rules
are those of [tests of application updates](app-updates.md). `AppVersion` and `AppVersions` ask the `viy` in `ViyVM.app`, also while pytest
only collects the tests.

### On another Mac

`VIY_MAC=studio pytest` runs the tests here, and their machines on the Mac that `viy macs` calls `studio`. The images are those over there;
files that a test copies are of this Mac. `ViyVM.app` is needed on both, because the library has no ssh of its own. `start="saved"` boots
there. See [VMs on other Macs](macs.md).

## When a test fails

The last line that pytest shows is the step in your test, and the message says what was there instead:

```
>       window.button("Delete").click()
E       viytest.VMTestError: No button "Delete" inside window with id "main" (in TextEdit) after 10 s.
E       Buttons there: "Save", "Save as"
```

With it come files: the screen, the state with all windows, the elements, the events of this test, with `network=True` the connections, and
with `record=True` a film. If the guest tools fell silent, `agent.txt` tells where they wait, and if the
[picture stood still](command-line.md#when-the-picture-stands-still), `state.txt` tells how old the screen is. pytest names the files under
*ViyVM*. They are in its temporary folder, or in the folder `VIY_TEST_REPORT` if that is set; then each of them is also a property
`attachment` of the test in the JUnit file of `--junitxml`, with the path from that folder. `vm.screenshot("name")` adds a picture of your
own, also to a test that passes.

With `keep_on_failure=True` the machine of the first failure is saved too, and `viy start <name>` goes on from there.

Reports show the screen, so they may show names of accounts. Values of accounts are not in them.

## Good to know

- One machine serves a class or a file, not several files. A test that has to share it goes into the same file.
- An element is only a way to look for it: nothing is asked before you do something with it, so it can be made before the window is there.
  For the same reason `if window.button("Save"):` is an error; `window.button("Save").all()` gives what is there now.
- When the machine could not start, the other tests of the same class fail at once and do not wait for it again.
- pytest-xdist does not make it faster: there is one machine for tests at a time on a Mac, and the workers wait for each other. If you use it
  for other tests, add `--dist loadscope`, which keeps the tests of a class together.
- A plugin that ends slow tests also counts the time a test waits for its machine.
- When a field took nothing of what `type` typed, or only its end, it is typed once more and the output says "the typed text was lost"; if
  that comes often in one place, look at the application.
- macOS may [correct what is typed](conditions.md#corrections-of-typed-text), for example the first letter in TextEdit. The condition
  `text_corrections(False)` stops that. `type` has the characters of the keyboard layout that is active in the VM; for others there are
  `paste` and `set`.

| Variable | |
|---|---|
| `VIY_TEST_IMAGE` | image for `viytest.Image.from_environment("…")` |
| `VIY_TEST_WAIT` | seconds to wait for a free place, 300 by default |
| `VIY_TEST_REPORT` | folder for the files of tests |
| `VIY_APP` | `ViyVM.app`, when it is not the one macOS finds |
| `VIY_MAC` | name of [another Mac](#on-another-mac) for the machines |

## Coming from ViyTest

The words are the same, written as Python writes them. What is said otherwise:

| ViyTest | viytest |
|---|---|
| `@Suite(.vm("a", fresh: .eachTest))`, `VM.current` | `@viytest.vm("a", fresh="each_test")`, the fixture `vm` |
| `afterFailure: .newMachine` | `fresh="after_failure"` |
| `.expect(.value("x"))`, `.expect(.gone)`, `.expect(.disabled)` | `.expect(value="x")`, `.expect(exists=False)`, `.expect(enabled=False)` |
| `.never(.exists, for: 1)` | `.never(exists=True, during=1)` |
| `element(.button) { $0.isEnabled }` | `element("Button", where=lambda e: e.is_enabled)` |
| `Condition.gone(.window("x"))` | `Condition.window("x").gone` |
| `vm.os >= .v(27)`, `@Test(.macOS(27...))` | `vm.os >= (27,)`, `@viytest.macos(27)` |
| `.vm("a", start: .saved, conditions: [.language("uk")])` | `viytest.vm("a", start="saved", conditions=[VMCondition.language("uk")])` |
| `vm.expect(run: "ls", output: "x")` | `vm.expect_run("ls", output="x")` |
| `vm.expectSystem(since: m, .added(.files, "/x"))` | `vm.expect_system(SystemExpectation.added("files", "/x"), since=m)` |
| `vm.expectNothingLeft(since: m, except: …)`, `expectDataKept(except: …)` | `allowing=…`, because `except` is a word of Python |
| `vm.update(old, to: new, by: .sparkle(signature: s) { app in … })` | `vm.update(old, new, by=viytest.Sparkle(s, steps))` |
| `new.permissionsLost(since: old)` | `new.permissions_lost(since=old)` |

What Python does not have:

- `viy make-test` writes tests in Swift only.
- Machines that several files share. In Swift the tests inside a suite may be in several files.
- With `VIY_MAC` ViyTest needs no `ViyVM.app` on this Mac, viytest does.
- The lines of `ConditionState` that `viy conditions` prints; the values themselves are there.

Both find elements by the same rules and say the same when they do not; the unit tests of both read the same samples.

## Examples

[Examples/Python](../../Examples/Python) has the tests of [Examples/Tests](../../Examples/Tests/Examples) in Python: TextEdit, the network,
conditions, and a small application of ours with its updates. Those of the updates need `Examples/build-probe.sh --releases` and are skipped
without it. In a copy of the repository, with the library installed as above:

```bash
Examples/build-probe.sh && VIY_TEST_IMAGE=sequoia .venv/bin/pytest Examples/Python
```
