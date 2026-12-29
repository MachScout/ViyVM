---
name: live-checks
description: Check a change of ViyVM on real macOS VMs with viy-e2e, the examples and LuLu. Use after changes in the guest tools, the runner, input, waiting, network, saved state, permissions or the image builder, and before a release. Not for unit tests.
---

# Live checks

Unit tests don't start a VM. Whatever touches the guest, the screen or time is proven only here.

## Before

1. `scripts/build.sh` in your own worktree, so that running VMs and MCP servers of others keep their programs. The debug build: a release
   build takes no account from `VIY_TEST_CREDENTIALS` and would open the Keychain of the person, also with `viy test`.
2. `Examples/build-probe.sh` for `sight` and `commands`. An old Probe looks like a fault of ViyVM.
3. An image with Accessibility for each macOS to check, with a name that ends in `-ax`: `viy-e2e` decides from the name whether
   Accessibility is expected. Make one with `viy image build <name>-ax --ipsw 15.6.1 --accessibility --accept-license`.
4. The user of that image in `images/test-credentials.json` of the folder with the VMs: `{"user": "…", "password": "…"}`. Build the image
   with `--account <this file>`. Never print the file.
5. New guest tools in the image, if the guest has changed: `build/viy-e2e refresh-tools <image>`. Without that the scenarios test the old
   ones. `VIY_UPDATE=1` updates only the VM of one run.
6. `viy list`: macOS runs two VMs at a time. Leave VMs alone that you did not make.

## Run

```bash
build/viy-e2e <scenario> <image>
```

| Changed | Scenarios |
|---|---|
| Guest tools, Accessibility | `tools`, `elements`, `sight`, `textedit` |
| The link of the guest tools | `link`, with an image whose guest tools are older than this build. A program in the VM tries to pass for them |
| Input and waiting | `input`, `mouse`, `waits`, `work`, `textedit <image> 5` |
| The picture of the screen and whether it stands still | `frozen`. It stops processes on this Mac that draw for its own VM, for up to a minute. `VIY_QUIET` is how many seconds the desktop is left alone, 30 without it, and half of that an application in full screen |
| Commands, files, pasting | `commands`, `work` |
| Window, control by a person, recording | `window`, `screen` |
| Accounts | `credentials`; `no-tools` for a VM without guest tools |
| Pausing a VM; macOS Recovery and shutting down | `paused`, `recovery`. `paused` also saves a VM, so the screen of the Mac has to be unlocked |
| Start and end of a VM, its lock | `lost-disk`. It takes away a disk image of its own, not the disk with your VMs |
| `viy grant` | `permissions`; LuLu for its extension and filter from `VIY_LULU=<path of LuLu.app>` |
| Commands and copies that macOS asks about or refuses, Full Disk Access of the guest tools | `consent`, on macOS 13, 14 and the newest: each asks another way |
| Network | `network`, `address` (needs both places) |
| `viy ip`, a shared folder for one run | `one-run` |
| Saved state | `saved`, `address`. The screen of the Mac has to be unlocked |
| Journal | `journal` |
| Rules for agents | `policy`. The Mac needs a session with a screen: questions come up in a window |
| Conditions, the clock | `conditions` |
| What changed in the system | `system`; `VIY_QUIET` is how many seconds macOS is left alone, 60 without it |
| Updates of macOS | `updates <image> [beta\|release\|install]`. `install` really installs one: an hour or more, a download of many GB, and a license that only the owner may accept |
| Saved start | `ready`. The screen of the Mac has to be unlocked |
| `viy test` | `test-runs <image>,<image>`, from the folder of the repository, after `Examples/build-probe.sh` |
| Tests from the work of an agent | `make-test`, also after changes of the journal or of `ViyTest` |
| Time and tokens | `usage` |
| VMs on other Macs | `macs <image>` with a debug build, where this Mac plays both; `VIY_MAC=<name> viy-e2e macs <image over there>` for a real one. macOS asks at the screen whether ViyVM may read an external disk; behind a locked screen give the second home a folder on the startup disk, `VIY_FAR_HOME=<folder>`, and room for a copy of the image |
| `viy debug` | `debug`. Needs Xcode; it builds a small project of its own |
| `viy doctor` | `doctor` |
| Image builder | a whole build of the oldest and the newest macOS |
| `ViyTest` | `VIY_APP=$PWD/build/ViyVM.app VIY_TEST_IMAGE=<image> swift test --package-path Examples`, and `Examples/LuLu`. For updates of applications `Examples/build-probe.sh --releases` first |
| `viytest` | `PYTHONPATH=$PWD/Python VIY_APP=$PWD/build/ViyVM.app VIY_TEST_IMAGE=<image> Python/.build/venv/bin/python -m pytest -p viytest.plugin Examples/Python`, after `Examples/build-probe.sh --releases`. Run `test_saved_start.py` twice: the second run goes on from the desktop that the first one saved |
| `viy test` on several Macs | `test-macs <image>,<image>`, from the folder of the repository, with a debug build and both places for VMs free. The first image is the one that the other Mac has |

- At least on macOS 13 and on the newest one; before a release on all five.
- A scenario ends with `PASSED` or `FAILED` and its exit code. Read them, also from a queue of scenarios: a script that only counts lines
  has hidden a failure before.
- `VIY_KEEP=1` leaves the VM of a failed run for a look. Delete it afterwards.
- `VIY_FILTER=<name>` lets `test-runs` take only some of the examples: with all of them it lasts 20 minutes on two systems.
- One green run proves little for a fault that comes now and then: repeat it, and write down how many times.

## What makes checks fail falsely

- A Swift build, or any other load, at the same time. Two VMs of macOS 27 at once.
- The first text recognition after a build takes up to three minutes; the system prepares it once for each new `viy-ocr`.
- Another program that reads pictures with the text recognition of macOS at the same time.
- A slow external disk while the display of the Mac is off.
- The scenario uses a folder that macOS protects (Desktop, Documents, Downloads, data of an application in a sandbox): a question comes on
  the screen of the VM and the command waits for it. macOS never asks about an application without a certificate or with the one of the
  guest tools, so take TextEdit to see it.

## After

Say which scenarios passed on which systems, what failed and why, and what was not run. Numbers and findings that others need go to
`docs/results/`. `viy list` must show no VM named `test-…` that is yours.
