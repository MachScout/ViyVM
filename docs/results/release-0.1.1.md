# Version 0.1.1: what was checked

Date: 2026-12-30. Host: macOS 27.4, M1 Pro. Guests: 13.6, 14.6.1, 15.6.1, 26.6.2 and 27.3.1, all of the v1 hardware model: copies of older images
with the guest tools of this version, and one image of 27.3.1 that was built anew. One or two VMs at a time, some of the time beside one that was
not part of the checks.

## Scenarios on VMs

`viy-e2e`, debug configuration, on images that lie on an external SSD. The numbers are seconds, with the start of the VM.

| | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| `link` | 42 | 65 | 68 | 66 | 75 |
| `tools` | 47 | 63 | 65 | 68 | 79 |
| `elements` | 32 | 45 | 47 | 51 | 60 |
| `sight` | 67 | 79 | 82 | 91 | 103 |
| `input` | 59 | 67 | 69 | 73 | 74 |
| `waits` | 57 | 67 | 70 | 76 | 83 |
| `work` | 34 | 47 | 49 | 54 | 57 |
| `textedit` | 55 | 57 | 58 | 64 | 67 |
| `mouse` | 31 | 42 | 45 | 48 | 51 |
| `commands` | 87 | 103 | 106 | 112 | 122 |
| `window` | 38 | 52 | 53 | 54 | 57 |
| `screen` | 33 | 42 | 44 | 48 | 53 |
| `credentials` | 103 | 111 | 113 | 121 | 104 |
| `no-tools` | 52 | 72 | 69 | 74 | 86 |
| `consent` | 157 | 167 | 171 | 186 | 266 |
| `paused` | 72 | 96 | 96 | 94 | 97 |
| `recovery` | 45 | 60 | 59 | 64 | 69 |
| `debug` | 76 | 91 | 100 | 101 | 120 |
| `one-run` | 51 | 66 | 70 | 73 | 80 |
| `permissions` | 234 | 234 | 225 | 266 | 429 |
| `policy` | 39 | 54 | 53 | 56 | 62 |
| `system` | 257 | 269 | 262 | 269 | 301 |
| `journal` | 26 | 38 | 40 | 42 | 53 |
| `make-test` | 76 | 79 | 82 | 85 | 96 |
| `usage` | 33 | 43 | 46 | 47 | 54 |
| `doctor` | 14 | 26 | 26 | 28 | 30 |
| `macs` | 48 | 69 | 73 | 77 | 94 |
| `saved` | 93 | 131 | 148 | 136 | 147 |
| `network` | 107 | 130 | 138 | 143 | 157 |
| `ready` | 141 | 174 | 359 | 208 | 543 |
| `conditions` | 207 | 243 | 254 | 279 | 315 |
| `frozen` | 276 | 234 | 247 | 243 | 263 |
| `updates beta` |  | 203 | 155 | 153 | 86 |
| `updates release` |  | 209 | 179 | 175 | 93 |
| `address` | 40 |  |  |  | 86 |

The table has a run that passed. What did not pass at first is below.
`updates` only looks and installs nothing; ViyVM knows no beta of macOS 13. Also passed: `lost-disk` on 13.6, and with two VMs at once
`test-macs` (122 seconds) and `test-runs` (1122) on 13.6 and 15.6.1.

The tests in `Examples`:

| | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| Swift | 25 passed, 8 min 1 s | 25 passed, 9 min 58 s | 25 passed, 10 min 9 s | 25 passed, 11 min 22 s | 25 passed, 14 min 6 s |
| Python | 27 passed, 2 skipped, 7 min 52 s | 27 passed, 2 skipped, 10 min 1 s | 27 passed, 2 skipped, 10 min 20 s | 27 passed, 2 skipped, 11 min 22 s | 28 passed, 1 skipped, 13 min 49 s |

## What failed

- **`link`, once on 13.6 and once on 27.3.1,** within half a minute and with both VMs running: `ViyGuestTools` was ended by force and had no link
  again in 20 seconds. Usually it takes one to three. **The cause is not known.** Afterwards the scenario passed 21 times of 21, and in another
  check the program came back 32 times of 32 after many false calls. In the code a dial from the host to the guest that never ends would have
  looked the same. Such a dial now ends after 3 seconds and is written into the log of the VM; a unit test covers it. No such line was seen since,
  so this may not have been it.
- **`input` on 27.3.1, once:** a fault of the scenario. It typed into a shell that was only just starting, and that loses keys: in 1 of 25 new
  windows, in none of 25 lines once the prompt was there. Now the scenario waits for the shell, and passed on all five versions.
- **`system` on 13.6, four times of four with one image:** 29 seconds after the start macOS writes `/private/var/root/Library/Preferences/memoryanalyticsd.plist`,
  once for each installation, and ViyVM shows it as a change. An image with the guest tools of 0.1.0 has had this file for days, so it is not
  new in this version. With an image where the file was there already the scenario passed; the table has this run.
- **`network` on 15.6.1, twice:** a fault of the scenario. It compared the speed of two downloads from a server for measuring, and that slows down
  whoever asks often: this Mac itself, without a VM, got 81, 41, 15 and 0 MB/s one after another. Once it was 0 without the relay, and that
  passed. Now the scenario takes 60 MB from Apple, the better of two, and only whole ones count. It passed on all five versions, with 34 to
  54 MB/s through the relay and 47 to 55 without.
- **`saved` on 14.6.1, once,** while an image was being built beside it: some seconds after the VM went on, its clock was about 2 seconds late.
  **The cause is not known.** Afterwards the scenario passed three times of three, and in five more pauses the clock was never off by more than
  0.1 seconds in the 25 seconds after.
- **`elements` on the image that was built anew, 4 times of 6:** right after its first start Safari gave no answer for a moment, in a measurement
  1.7 seconds long, and an action on an element by its ref ended with "The application does not answer". Nothing was pressed then. An action by
  name waits by itself and did not fail. On the older image of 27.3.1 it did not come in 7 runs. The code that acts is that of 0.1.0.
- `system` with an image whose guest tools the scenario has to update itself: after the restart the job that had done the update is gone, and is
  shown as a change. A mark that is set right after `viy tools update` can show this.

## A whole image

`viy image build --accessibility` of 27.3.1 from Apple's IPSW took 20 minutes 41 seconds and needed nobody. With VMs of this image `tools`, `input`
and `commands` passed, and `elements` as told above.

## Unit tests

1330 in Swift (57 `Shared`, 176 `Guest`, 1003 `Host`, 94 `ViyTest`) and 456 in Python passed, one in Python was skipped.

## Not checked

- `address` on 14.6.1, 15.6.1 and 26.6.2.
- A whole image build of any macOS but 27.3.1.
- Touch ID itself, a bundle written by VirtualBuddy (a rebuilt one was used), and the refusal of a VM that runs in Tart (only a stand-in for its
  lock).
- The Pause buttons of the application and of the window.
- `Examples/LuLu` and 27.4 Beta.
- The packed and notarized ZIP: it is made only from `master`.
