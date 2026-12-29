# Tests and more for agents: work plan

The owner chose these features on 2026-12-25. Each is built in a session and a branch of its own. The branches are then merged into
`feature/next`, and everything is checked on real VMs together, there. This plan says what each feature is and where it lives, so that the
parts fit together. How it is done inside is up to the session.

| Topic | Command | Tool for agents | In ViyTest | Guide |
|---|---|---|---|---|
| `updates` | `viy update` | `vm_update` | | `updates.md` |
| `saved-start` | `viy image ready` | | `.vm(…, start: .saved)` | `saved-start.md` |
| `test-runs` | `viy test` | | | `test-runs.md` |
| `system-changes` | `viy system` | `vm_system_changes` | `vm.systemChanges(…)` | `system-changes.md` |
| `app-updates` | | | `AppVersions`, `vm.update(…)` | `app-updates.md` |
| `conditions` | `viy conditions` | `vm_conditions` | `.vm(…, conditions:)` | `conditions.md` |
| `doctor` | `viy doctor`, Homebrew | | | `getting-started.md` |
| `journal` | `viy journal` | | | `journal.md` |
| `macs` | `viy macs`, `--mac` | names such as `studio/test-1` | `VIY_MAC` | `macs.md` |
| `make-test` | `viy make-test` | `vm_make_test` | | `make-test.md` |
| `usage` | `viy usage` | | | `usage.md` |
| `policy` | `viy policy` | answers `not_allowed`, `not_approved` | | `policy.md` |
| `python` | | | the same in Python | `python-tests.md` |

`macs`, `make-test`, `usage` and `policy` begin when `journal` is in `feature/next`.

## Rules for every session

- Work in a branch `feature/<topic>` that begins at `feature/next`. Commit there. Don't push, don't merge, leave `master` alone.
- **Don't start VMs** and don't touch the Keychain: the owner wants the live checks together, after the merge. Write the scenario for them
  (`Host/Sources/viy-e2e/<Topic>Checks.swift`, or a test in `Examples/Tests/Examples`) so that it can be run then as it is, and say what it
  has to prove. What macOS really does is an assumption until then: write such assumptions down, next to the code that rests on them and in
  the report.
- Every feature has files of its own, and most of them are there already as empty places: `Part` in the daemon, `MethodFile` in the
  runner, `ToolFile` in the MCP server, a command in `Host/Sources/viy`, a scenario in `viy-e2e`. New types of the protocol go into a new
  file in `Shared/Sources/ViyProtocol`. The command stays hidden (`shouldDisplay: false`) until it works.
- A file that others use too gets the smallest change that does it. Don't tidy up around it.
- Leave `CHANGELOG.md`, `README.md`, `docs/README.md`, `docs/architecture.md` and the guides of others alone. What they should say about
  the feature goes to the end of the message of the last commit, under *For the guides*.
- Old guest tools stay in images for long. A host that meets them says `tools_outdated` with a hint, by the capabilities of `Hello`, and
  never fails in a way that nobody understands.
- Unit tests cover everything that needs no VM: parsing with real samples of output, rules, texts of errors, the shape of answers.
- Agents pay for every word: the description of a tool says what it is for and what is special, in two or three sentences. `hint` of a
  `ToolFile` is only for what no description can hold.
- Many sessions build on one Mac. `nice -n 10` before every build and test, `-j 3` for `swift build` and `swift test`. A test that fails
  only because the Mac is busy is run once more alone; its limits are not changed for that.
- A question to the owner does not stop the work. Choose what fits the rules of [AGENTS.md](../../AGENTS.md), and tell it in the report.
- Done: `scripts/test.sh` and `scripts/check-repo.py` pass, everything is committed, and the report says what works, what is not made, what
  the live check has to prove, and which decisions the owner may want to change.

## updates: a newer macOS, also a beta, without an Apple Account

A VM is moved to the developer beta and updated in place, and nobody signs in to an Apple Account in it.

- `viy update status <vm>`: version, build, channel, free space, what Apple offers now. `viy update channel <vm> beta` and `release`.
  `viy update install <vm>` installs what is offered and ends when the VM is back with the new version.
- The way is the one that the author of VirtualBuddy described
  ([discussion 194](https://github.com/insidegui/VirtualBuddy/discussions/194), for macOS 27 in the
  [comment of June 2026](https://github.com/insidegui/VirtualBuddy/discussions/194#discussioncomment-17407244)): root sets two values of
  `com.apple.MobileAsset`, the audience and the address of the catalog, and sends HUP to `mobileassetd` and `betaenrollmentd`. The way back
  is to delete both values.

  | macOS | `MobileAssetAssetAudience` |
  |---|---|
  | 14 | `77c3bd36-d384-44e8-b550-05122d7da438` |
  | 15 | `98df7800-8378-4469-93bf-5912da21a1e1` |
  | 26 | `832afda4-7283-41da-a95b-75f4a151e473` |
  | 27 | `621ba5ab-54b6-4a71-891a-425ac0ce4551` |

  The other value is `MobileAssetServerURL-com.apple.MobileAsset.SoftwareUpdate`; the whole addresses are in the discussion. For macOS 13
  nothing is known. People there report that it stopped working for some versions of 15 and that one beta of 27 did not install.
- The table lives on the host, so that a new version of macOS needs no new guest tools; the values can also be given by hand.
- After a change of the channel the command asks what is offered, and tells that. "Apple offers no beta now" is an answer, "ok" is not.
- The installation needs the password of the VM's user. It goes only through the virtual keyboard, as with `viy grant`: never to
  `softwareupdate`, never to the guest tools.
- The VM restarts by itself several times and is silent for long. The runner has to wait for that, and to tell how far it is.
- Before it begins: enough free space, no saved state, and the advice to make a copy, which takes a second.
- In ViyVM.app: *macOS Updates…* for a running VM, with the version, a switch for the beta, what is offered, and *Install*.
- Files: `Updates.swift` in the daemon, `Updates/` in the runner, `UpdateTools`, `ViyCore/BetaChannels.swift`, `Words+Updates.swift`.

## saved-start: every test from a state that is ready

A machine goes on from a saved desktop in 5 to 8 seconds instead of booting for 25 to 30, so `fresh: .eachTest` becomes cheap.

- `.vm("sequoia", start: .saved)`: the first run boots a copy, waits until it is calm, saves it and keeps it as an image with a state; all
  machines after that are copies of it. It works together with `.prepared(…)`.
- `viy image ready <image>` makes the same for people and agents: an image whose copies start at once.
- It is made anew when anything it rests on changes: the image, the version of ViyVM and of the guest tools, macOS of this Mac, the
  settings of the VM, network control, the conditions.
- A state fits only one ECID and one MAC address, so two copies can't run at a time. Tests have one machine at a time anyway.
- If a state can't go on, for example because the screen of the Mac is locked, the machine boots as usual and the output says why. A test
  never fails for that. The same when the guest tools stay silent, which happened in 2 of about 100 resumes on macOS 13.6.
- Files: `SavedStart.swift`, `Machine.swift`, `Images.swift` in ViyTest, `Image.swift` of `viy`.

## test-runs: one command for all versions of macOS

`viy test` runs a package of UI tests on several images and makes one report.

- `viy test --package-path UITests --images ventura-ax,sequoia-ax --out out`, or `--macos 13,15,27`, which takes the newest image with
  Accessibility of each. What is always the same stays in a small file of the package, so that CI and people call only `viy test`.
- It builds once and runs `swift test --skip-build` for each image, with `VIY_TEST_IMAGE`. One run at a time on one Mac. The part that
  hands out runs knows *places*: this Mac is one; another one is a Mac by name, given to the run as `VIY_MAC` (see `macs`).
- `out/index.html`: a page without anything from the internet: tests against systems, with passed, failed, skipped, known issues and the
  time; for a failure the message, the line, the pictures, the film. `out/junit.xml` for CI, `out/report.json`, `out/summary.md`, which
  also goes to `GITHUB_STEP_SUMMARY` when that is set.
- `--retry 1` runs failed tests again on a new machine. One that passes then is shown as unstable, not as passed.
- Exit codes: 0 passed, 1 tests failed, 2 could not run. After Ctrl-C no process and no VM of it is left.
- Files: `TestRuns.swift` of `viy`, `ViyCore/TestRuns/`.

## system-changes: what an installer did

- `viy system mark <vm>` remembers the state, `viy system changes <vm>` compares with it. For agents `vm_system_changes`. In ViyTest a mark,
  the changes since then, and expectations: this was added, nothing else was, after the removal nothing is left.
- What counts: files where software puts itself, launch daemons and agents, background items, system extensions, kernel extensions,
  packages, users and groups, `/etc`, helpers, certificates, profiles, permissions, network settings and the firewall, listening ports.
- The daemon reads it as root, keeps the mark in the VM where only root can read it, and compares there. The host gets the result.
- macOS changes things all the time. What is left out is a list with reasons, and two marks with nothing between them have to show nothing.
- What can't be read is told as unknown. A mark should take no more than ten seconds.
- Files: `SystemState.swift` in the daemon, the parts without root in `ViyGuestCore/System/`, `System/` in the runner, `SystemTools`,
  `SystemChanges.swift` in the protocol, in ViyTest and of `viy`.

## app-updates: from an old version of the application to the new one

- `AppVersions(in: folder)` finds older versions (`.app`, `.zip`, `.dmg`, `.pkg`), reads version, identifier and signature, and gives them
  as arguments of a test: all, the oldest, the last three.
- `vm.install(old)`, then the test uses the application, then `vm.update(to: new, by: …)`: put in place of the old one, by an installer
  package, or by Sparkle with a feed that the test serves itself.
- After it the library can tell: the version, whether the signature still means the same application for macOS (otherwise permissions are
  lost), whether settings and documents are as they were, whether helpers, daemons and extensions are of the new version and no old
  process is left.
- An example with two versions of Probe.
- Files: `AppVersions.swift` and `AppUpdate.swift` in ViyTest, `Examples/`.

## conditions: what an application finds around it

- `viy conditions <vm> --language uk --time-zone Europe/Kyiv --time "2027-03-28 01:59:50" --free-space 500MB --appearance dark`, `--reset`,
  and without options what is set. For agents `vm_conditions`. In ViyTest `.vm(…, conditions: [.language("uk")])` for the machine and a call
  inside a test; between tests everything goes back.
- Language and region of the whole system need a new login; for one application there are arguments at its start.
- Time: network time is switched off, and the clock goes on from the given moment. The runner sets the clock after a resume and has to
  respect that.
- Free space: a file whose blocks are reserved but not written, so that the disk on this Mac does not grow.
- Also appearance, contrast, less motion, bigger text. Each says "ok" or what went wrong.
- Files: `Conditions.swift` in the daemon, in the protocol, in ViyTest and of `viy`, `Conditions/` in the runner, `ConditionTools`.

## doctor: is this Mac ready

- `viy doctor` checks what people stumble over, and for each problem says what to do: chip and version of macOS, free space, the folder
  with the VMs (there, APFS, writable), the signature of the application, places for VMs, leftovers of builds and of stopped runners,
  images without Accessibility or with old guest tools, images whose account is missing, sleep and lock of the screen for a Mac that runs
  tests, Swift for ViyTest, whether the agents on this Mac know the MCP server and its path is right. It changes nothing by itself.
  `--json`, and exit code 1 when something will not work.
- Homebrew: a cask that installs `ViyVM.app` and `viy`, made for each release by a script; `brew style` and `brew audit` accept it. The
  repository of the tap is made by the owner.
- Files: `Doctor.swift` of `viy`, `ViyCore/Doctor/`, `scripts/`.

## journal: who did what

The base of the four features below. The runner of a VM writes what every client asked it to do, and the MCP server every call of a tool,
with time, outcome and size. Values of accounts are never in it. `viy journal` shows it.

## macs: VMs on more than one Mac

macOS runs only two VMs at a time on one Mac.

- `viy macs add studio <name for ssh>`, `viy macs` with the state of each, `remove`. `--mac studio` or `VIY_MAC` for the commands about VMs;
  for agents `vm_list` shows the VMs of all Macs, and the other tools take `studio/test-1`; ViyTest takes `VIY_MAC`.
- Only `ssh` of macOS, with the keys and settings of the person, and never a question for a password. No service, no open port. Commands
  are the `viy` over there with `--json`; the link to a VM is its socket, forwarded by one connection for each Mac.
- Files go through a temporary folder over there. Accounts stay on their Mac: their values never go over the network.
- A runner has to live in the session of the user who is logged in there, not in that of `ssh`: window server and Keychain are only there.
- The same version of ViyVM on both sides, as ViyTest demands it already.
- Without a second Mac it is tried with a stand-in for `ssh` in debug builds that runs the command here with another folder.

## make-test: from the run of an agent to a test without AI

- From the journal of one agent in one VM comes a Swift file for ViyTest: clicks by name, identifier and row; waits become expectations;
  commands become `vm.run`; accounts stay `typeCredential`. Looks, failed tries and pauses are left out.
- A click by coordinates needs the element that was there: the runner looks it up when the click is made. If there is none, the
  coordinates stay, with a comment.
- A test without a single expectation says so, in the answer and in the file.
- What comes out has to compile: a unit test builds samples against ViyTest.

## usage: time and tokens

- For each run of an agent: how long, how much of it in tools, in waiting and in the model; calls by tool; the size of answers in tokens,
  which is an estimate and is called one; pictures; errors and repeated calls; the most expensive calls. Two runs side by side.
- With the transcript of Claude Code (`--transcript`) the real numbers of tokens. No prices in the code.

## policy: what agents may do

The base for the security of version 1.

- Rules of a VM, and those that new VMs get: commands (none, as the user, as root), files (which folders of this Mac), accounts, network,
  permissions, deleting. Each is *allow*, *ask* or *deny*. What is not set works as today.
- *Ask*: the person sees who wants what, in the window of the VM and in ViyVM.app, and the call of the agent waits. Without an answer it is
  refused.
- The runner enforces it, because the tools are not the only way to it; making and deleting VMs is decided before the runner exists.
  It tells agents from people by the client, and an agent that runs `viy` in a shell of the Mac looks like a person: the guide says so.
- Every decision is in the journal.

## python: the same tests in Python

- `Python/viytest`, a package for pytest in the style of `ViyTest`: the same words for machines, elements, waits and expectations, written
  the way Python writes them. Who knows one can read the other. No pauses to write, more than one match is an error, a failed test brings
  the same files.

  ```python
  import viytest

  @viytest.vm("sequoia")
  class TestMyApp:
      def test_saves(self, vm):
          vm.install(APP)
          window = vm.launch("com.example.app").window(id="main")
          window.text_field(id="name").type("Alice")
          window.button(id="save").click()
          window.element(id="status").expect(value="saved")
  ```

- Elements are found through Accessibility by the rules of `ElementTarget`. The two libraries must not drift apart: either the runner
  answers for both, or both pass the same samples from one file.
- It speaks to the runner over its socket, as `ViyTest` does, and makes, starts and deletes VMs with `viy … --json`. It needs only pytest
  and the Python 3.9 that comes with Xcode, or a newer one. The same variables: `VIY_TEST_IMAGE`, `VIY_TEST_WAIT`, `VIY_APP`.
- For `viy test`: a run gives a JUnit file with pytest's `--junitxml`. A failed test puts its files into the folder `VIY_TEST_REPORT`, if
  that is set, and names each of them there in a property `attachment`, with the path from that folder.
- Unit tests with a made-up runner; `scripts/test.sh` runs them. An example for the application of `Examples/Probe`.
- What the others add to `ViyTest` comes to Python after the merge.

## Together, after the merge

1. Unit tests, `check-repo.py`, a build of everything.
2. New guest tools in copies of the five images; the older scenarios on macOS 13.6 and 27.3.1, so that nothing old is broken.
3. The new scenarios on all five versions where they make sense; a real update to a beta on one VM; a real run of `viy test` on all five.
4. A run of an agent with the new tools, and a test made from it.
5. Guides, changelog, results.
