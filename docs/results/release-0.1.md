# Version 0.1.0: what was checked

Date: 2026-12-29. Host: macOS 27.4, M1 Pro. Guests: 13.6, 14.6.1, 15.6.1, 26.6.2 and 27.3.1, all of the v1 hardware model: copies of older images
with the guest tools of this version.

Much was checked while it was made: [live checks](live-checks.md), [network window](network-window.md), [registry](registry.md),
[a picture that stands still](frozen-picture.md). This is one more run of everything with the code of the release, one VM at a time. A run two
days before, with 27.4 Beta (26D5036l) too, passed 16 scenarios on it; it was before the corrections after the security audit.

## Scenarios on VMs

`viy-e2e`, debug configuration, on images that lie on an external SSD. A release build takes no test accounts from a file and would open the
real Keychain of the user. The numbers are seconds, with the start of the VM.

| | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| `refresh-tools` | 52 | 68 | 100 | 98 | 113 |
| `link` | 41 | 66 | 67 | 66 | 70 |
| `tools` | 47 | 65 | 65 | 68 | 71 |
| `elements` | 33 | 46 | 47 | 51 | 55 |
| `sight` | 64 | 81 | 85 | 94 | 100 |
| `input` | 49 | 62 | 63 | 67 | 67 |
| `waits` | 55 | 69 | 70 | 77 | 79 |
| `work` | 34 | 45 | 49 | 62 | 65 |
| `textedit` | 42 | 57 | 60 | 64 | 66 |
| `mouse` | 31 | 44 | 46 | 47 | 52 |
| `commands` | 84 | 103 | 106 | 115 | 117 |
| `window` | 39 | 53 | 52 | 54 | 57 |
| `screen` | 32 | 43 | 44 | 49 | 54 |
| `credentials` | 48 | 65 | 62 | 69 | 73 |
| `no-tools` | 49 | 75 | 69 | 75 | 82 |
| `permissions` | 276 | 298 | 308 | 352 | 504 |
| `policy` | 40 | 51 | 54 | 55 | 57 |
| `system` | 240 | 272 | 266 | 273 | 289 |
| `journal` | 26 | 39 | 40 | 43 | 44 |
| `make-test` | 73 | 80 | 81 | 88 | 93 |
| `usage` | 31 | 44 | 47 | 47 | 51 |
| `doctor` | 14 | 25 | 26 | 29 | 31 |
| `macs` | 46 | 71 | 73 | 78 | 84 |
| `saved` | 94 | 123 | 125 | 127 | 135 |
| `network` | 92 | 115 | 122 | 124 | 133 |
| `ready` | 142 | 154 | 241 | 203 | 279 |
| `conditions` | 207 | 264 | 271 | 307 | 306 |
| `frozen` | 257 | 309 | 279 | 303 | 302 |
| `address` | 33 |  |  |  | 62 |
| `updates beta` |  | 216 | 154 | 52 | 62 |
| `updates release` |  | 234 | 175 | 182 | 69 |
| `lost-disk` | 48 |  |  |  |  |

`textedit` ran five times in the same VM. `updates` only looks and installs nothing; ViyVM knows no beta of macOS 13, as
[the guide](../guide/updates.md) says, and this scenario begins with one. `test-runs` and `test-macs` need two versions at once and ran on 13.6
and 15.6.1: 1029 and 122.

The tests in `Examples`:

| | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| Swift | 25 passed, 7 min 35 s | 25 passed, 9 min 36 s | 25 passed, 10 min 16 s | 25 passed, 11 min 14 s | 25 passed, 13 min 39 s |
| Python | 27 passed, 2 skipped, 7 min 22 s | 27 passed, 2 skipped, 9 min 34 s | 27 passed, 2 skipped, 10 min 46 s | 27 passed, 2 skipped, 11 min 17 s | 28 passed, 1 skipped, 13 min 24 s |

What had failed, and was corrected:

- **System Settings did not open**, in `conditions` on 27.3.1 and 13.6. ViyVM closes System Settings and opens it anew, and for a moment macOS
  still sends the link to the one that ends: error -600. Three of the first four runs on 27.3.1 had it. Now ViyVM tries again for up to 5
  seconds.
- **The free space was not held** on 26.6.2, right after a restart: 97 GB stayed free instead of 700 MB. When something wrote a few megabytes
  between two looks, the guest tools gave back everything and began anew, and the last of six tries could end so. Now they give back only
  what is missing. With a program that writes and deletes 10 MB all the time it had failed once in 12 times; now it held 50 times of 50.
- `conditions` on 27.3.1 found more free space than it had asked for: macOS deletes what it can do without when the disk of a new VM is nearly
  full for the first time, up to 6 seconds after the command. [The guide](../guide/conditions.md) says so now, and the scenario asks again.
  After that it passed three times of three on 27.3.1.
- `no-tools` and `textedit` on 14.6.1 had begun while the login was still going on. The scenarios wait for it now, and
  [the guide](../guide/accounts.md) warns of it where there are no guest tools.

After the last of these corrections, which was in the guest tools, `refresh-tools`, `tools` and `conditions` ran again on all five versions,
and the tests of conditions in Python on 13.6 and 27.3.1. The other scenarios were not repeated with it.

`Examples/LuLu` ran two days before on 27.3.1 in 23 min 28 s: 47 tests passed, 6 showed faults of LuLu that are known.

ViyVM watched for a picture that stands still. In the run two days before that came up once by itself, in `ready` on 13.6: 28 seconds after
the start of macOS, with a load of 87 in the VM, and no new picture came in the three minutes until the VM ended. The scenario passed.

In one copy of 27.3.1 four small black blocks, 320 points apart, were in every second picture or so for at least three minutes: macOS draws
into two surfaces in turns, and one of them had them. They were gone as soon as a window had been opened and closed there. None of 137 other
pictures of VMs from these days has them. The cause is not known.

## A disk that goes away

`network` on 13.6 failed once. The guest tools had been silent since the VM went on from a saved state, and three minutes later the external SSD
lost its connection for four seconds. The VM ran on without its folder, and `viy` could not reach it. After a restart of the Mac the scenario
passed. Since then ViyVM notices that the disk is gone. This was checked with disk images that were taken away by force:

- `lost-disk`, a VM with an empty disk: it ends at once when the disk comes back at once, and when the disk stays away. With the runner from
  before the change the scenario fails.
- macOS 13.6 while it wrote to its disk: the VM ended in half a second, `viy list` told the reason, and it started again. The first time the
  runner crashed at the end, because it could not write its journal. That is corrected, `lost-disk` looks for it now, and both passed again.

## A whole image build

With the consent of the owner to Apple's license, 27.3.1 was built once from the IPSW on the disk to a finished image, with Accessibility,
by the debug build: 17 min 28 s, without a second try. The installation took 6 min 21 s of it, and for 4 min 44 s the builder waited until
macOS had done its own work after the first login. That wait had not been seen in a whole build before.

It helps: a copy of the new image was at rest 77 seconds after its first start and 60 seconds after its second. A copy of an image without that wait
had needed 370 and 80. On copies of the new image passed, in seconds: `tools` 72, `elements` 57, `sight` 102, `input` 69, `waits` 85, `work`
61, `commands` 120. `tools` had failed first, because it knows an image with Accessibility only by a name that ends in `-ax`.

## Unit tests

1135 in Swift (53 `Shared`, 157 `Guest`, 925 `Host`) and 452 in Python passed, one in Python was skipped. Two things had come up before:

- In three of four full runs one or two tests of `ViyRunnerTests` ran out of time, each time others. Alone they passed nine times of nine. The
  tests of `ViyTest` that open disk images run beside them: Finder and the open panels of other applications then look at each new disk, and
  took more than eight processors for half a minute. `scripts/test.sh` runs these tests last now. After that the tests that had failed passed
  three times of three.
- One test in Python held the number of the version.

## After the security audit

An AI model went through the code, and what it found to be serious was corrected ([security](../../SECURITY.md)). Everything in the tables
above ran with these corrections.

## Accounts without guest tools

`no-tools` takes the guest tools out of a copy and types an account into a page of Safari. Without a permission for the account no password
was typed. The answer says that nobody checked the field.

## Not checked

- The question in the window of a VM before a person types a password without guest tools, and the question of the application about shared
  folders, on the screen.
- With the corrections after the audit: `Examples/LuLu`, and 27.4 Beta.
- `address` on other versions than 13.6 and 27.3.1, `lost-disk` on another than 13.6.
- A whole image build of another version than 27.3.1 with this code.
- The packed and notarized ZIP: it is made only when the version is published.
- What [live checks](live-checks.md#not-checked) and [registry](registry.md) name: another Mac over a real `ssh`, a registry over HTTPS, a
  real CI system, Homebrew, Touch ID for rules that allow more, pytest 7, any other Mac.
- Why the picture stands still now and then, and why the guest tools of 13.6 sometimes stay silent after going on from a saved state. Both
  are known faults of this version.
