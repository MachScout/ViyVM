# One command for all versions of macOS

`viy test` runs a folder of [UI tests](ui-tests.md) on several images, one after another, and makes one report. The tests are written in
Swift, or in Python with [pytest](#tests-of-pytest).

```bash
viy test UITests --macos 13,15,27 --out out
```

It builds the tests once, and then runs them on each system. Without a folder it takes the current one. `--macos 15` takes the newest
image of macOS 15 with Accessibility; `--images ventura-ax,sequoia-ax` takes images by name. The tests have to leave the choice of the
image to it:

```swift
@Suite(.vm(.fromEnvironment(default: "sequoia"))) struct MyApp { … }
```

A test that names an image itself runs on that one every time. For tests in Swift the report says so.

## The report

| File in `out` | For |
|---|---|
| `index.html` | People: tests against systems, and for each failure the message, the line, the pictures and the film |
| `junit.xml` | CI systems |
| `report.json` | Programs. `viy test --json` prints the same |
| `summary.md` | A page of a CI job; on GitHub Actions it is put there by itself |
| `files/` | What the tests attached, and `log.txt` with the whole output for each system |

The page needs no internet, and the folder can be moved, packed and downloaded. The next run replaces the report; other files in the
folder stay.

The time of a test is how long it had the VM, without the wait for its turn. The time of a system also has the start of the VM in it.

| Result | |
|---|---|
| passed, failed, skipped | As in Swift Testing |
| known issue | Passed, with an issue that `withKnownIssue` expects |
| unstable | Failed, and passed when it ran again |
| not run | It had no turn before the run ended |

When the test process crashes, the test that had the VM is shown as failed, with the last words of the process. Those after it are "not
run".

## Tests of pytest

A folder without `Package.swift` that has files such as `test_login.py`, or `conftest.py`, `pytest.ini` or `pyproject.toml`, is run with
`python3 -m pytest`. It takes the `python3` of `PATH`, so activate the environment that has pytest first. The report is the same, with these
differences:

- `--filter` and `--skip` are expressions as for `pytest -k`, such as `--filter "login and not slow"`, not regular expressions.
- After `--` come options for pytest, such as `-- -p no:cacheprovider`. Don't name files there: a failed test would not run again alone.
  `--filter test_login` also finds the tests of `test_login.py`.
- `skip` is shown as skipped, `xfail` as a known issue. Each set of parameters is a test of its own, and runs again alone.
- The time is that of the test itself, without its fixtures.
- While the tests run, a line says which one failed. Why it failed comes when all are over, because pytest writes its results then.
- After a crash the report has the results until then, but not the messages and files of the tests that failed before it.

The tests get the image in the variable `VIY_TEST_IMAGE`. A test can put files into the folder that `VIY_TEST_REPORT` names. They come
into the report when the test names each one as a property, with the path from that folder:

```python
def test_export(record_property):
    path = os.path.join(os.environ["VIY_TEST_REPORT"], "export.txt")
    …
    record_property("attachment", "export.txt")
```

It has been tried with pytest 8.4 and 9.2.

## Several Macs at once

macOS runs two VMs at a time on one Mac, and tests take only one of them. With [other Macs](macs.md) the systems are divided among them:

```bash
viy test UITests --macos 13,15,27 --macs here,studio,mini
```

`here` is this Mac; the other names are those of `viy macs`. Without `--macs` only this Mac is used, and without `here` in it this Mac runs
no VM.

- The package is built once, and the tests run here. Only their VMs are on the other Macs, so those need only ViyVM and the images.
- Each Mac takes a system as soon as it is free, one at a time, and first what only it has. The images are those of that Mac: `--macos 15`
  is the newest of macOS 15 there, and `--images sequoia-ax` one with that name.
- Failed tests run again on the same Mac.
- The report, the summary and the lines in the terminal say which Mac it was. In `junit.xml` it is the `hostname` of the test suite. The names of
  the tests do not change with it, so that a CI system knows them again when another Mac takes them.

A Mac that sleeps, has another version of ViyVM, or has nobody logged in is left out, and the report says why in one sentence. If another Mac has
the image, the run goes there and nothing is missing. If not, this system could not run, the others go on, and the exit code is 2. Each Mac is
asked once more before every run. If the connection is lost in the middle of a run, its tests fail; `--retry 1` tries them again on that Mac.

Tests of pytest go to other Macs in the same way. `viytest` has to be of the same version as ViyVM.

`viy test --mac studio` is the same as `--macs studio`, and so is `VIY_MAC=studio`. The option counts more than the variable, and the variable
more than `viy-test.json`.

The tests of several systems run at the same time on this Mac. A test that writes a file here, or listens on a port, has to use another one for
each system: `VIY_TEST_IMAGE` and `VIY_MAC` tell them apart.

## Failed tests once more

`--retry 1` runs failed tests again, and those that were not run, alone and on a new VM. A test that passes then is *unstable*, not
passed: look at its first failure, which stays in the report. A test with arguments runs again with all of them. A test that needs what
the one before it did will fail alone.

## What is always the same

`viy-test.json` in the folder with the tests keeps it, so that people and CI call only `viy test`:

```json
{
  "macos": ["13", "15", "27"],
  "retry": 1,
  "out": "../out",
  "environment": {"MY_APP": "/Applications/MyApp.app"}
}
```

| Key | |
|---|---|
| `macos` or `images` | The systems |
| `macs` | The Macs that run the VMs, such as `["here", "studio"]` |
| `retry` | 0 to 9 |
| `out` | Folder of the report, from the folder with the tests |
| `filter`, `skip` | Lists of regular expressions, as for `swift test`; for pytest of expressions, as for `-k` |
| `environment` | Variables for the tests; one that is set outside counts more |
| `options` | More options for `swift build` and `swift test`, such as `["-c", "release"]`, or for pytest |

Options of the command count more than the file. `--filter Login` runs only what fits; after `--` come more options for
`swift` or pytest.

## How it ends

| Exit code | |
|---|---|
| 0 | All tests passed, some maybe at the second try |
| 1 | Tests failed |
| 2 | No test failed, but not everything could run: the tests do not build, an image is missing, no Mac could take a system, a process ended too early |
| 130, 143 | Stopped by Ctrl-C or by a signal |

Ctrl-C ends the tests and deletes their VMs, here and on other Macs, and the report shows what is known until then. If `viy` itself is
killed, the tests end too and their VMs are deleted as well. When a Mac can't be reached at that moment, its VM switches itself off, and the next
tests there delete it.

## Good to know

- Of a Swift package only tests of Swift Testing run. Tests of XCTest are left out, and the report says how many.
- Tests that use no VM run on every system too, on this Mac. Leave them out with `--skip` if that takes long.
- A second `viy test` on the same Mac waits until the first one frees the VM, up to 300 seconds; `VIY_TEST_WAIT` changes that.
- Swift tests have been tried with Swift 6.4 of Xcode 27, not with older ones.

## On CI

It needs a Mac of your own with Apple silicon as a self-hosted runner, in the session of a user who is logged in: the hosted macOS
runners are VMs themselves, and macOS does not run in a VM of a VM. On that Mac: `ViyVM.app`, the images, no sleep. When the images are on
an [external disk](getting-started.md#where-the-vms-are), macOS asks once at its screen whether the runner may read it. This is an example
for GitHub Actions; it has not been tried on a real runner yet.

```yaml
jobs:
  ui:
    runs-on: [self-hosted, macOS, viy]
    steps:
      - uses: actions/checkout@v4
      - run: viy test UITests --macos 13,15,27 --out out
      - if: always()
        uses: actions/upload-artifact@v4
        with: { name: ui-tests, path: out }
```

Other CI systems take `out/junit.xml`. An unstable test is in it as passed, with a `flakyFailure`.

Reports show the screen, so they may show names of accounts. Passwords are not in them.
