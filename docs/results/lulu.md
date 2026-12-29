# LuLu 4.6.0 in tests without AI

Date: 2026-12-25. Package: [Examples/LuLu](../../Examples/LuLu). Image: `macos-27.3.1-v1-tools-ax`.

**State: the whole set passed twice in a row on 27.3.1, without failures.** 53 tests, 19 min and 17 min 40 s. Each run took six VMs; starting one took about 30 s. The images `lulu` and `lulu-kept` had been prepared before; preparing them adds several minutes. No other VMs were on the Mac during the two runs.

Six tests show a known bug each time (`withKnownIssue`): 21 (BUG-03), 24 (BUG-05), 33 (BUG-06), 54 (BUG-07), 56 (BUG-08) and 07, where `1abc` becomes one hour (BUG-10). If LuLu fixes one of them, the test fails and reminds us to remove the mark.

One case is still manual, 55. Partly manual are 53 (the state after a restart) and 37 (the extension killed by root).

Checked without a VM: the build has no warnings; without `LuLu.app` each test says at once what is missing, and no VM starts; the shell and perl lines for the server, UDP, background requests and the series of connections work on the host.

## Case → test

| Case | Test | Note |
|---|---|---|
| 01 | `FirstRun.setUp` | clean VM |
| 02 | `Alerts.block` | when LuLu allows a program silently (BUG-07), there is a message of its own for it, in all tests with alerts |
| 03–06, 08, 09 | `Alerts.details`, `aboutTheProgram`, `endpoint`, `once`, `expires`, `processLifetime` | 08 waits until the minute is over |
| 07 | `Alerts.wrongTime`, `almostTime` | see below; the second is `withKnownIssue` |
| 10–20 | `Rules.views`, `search`, `wrongInput` (12–14), `precedence`, `disable`, `edit`, `delete`, `folder`, `capitals` | |
| 21 | `Rules.url` | `withKnownIssue`, BUG-03 |
| 22, 23 | `Rules.exportAndImport`, `cleanup` | 22 also brings the rules back from the file |
| 24 | `Rules.importNonsense`, `importWithoutRules` | the second is `withKnownIssue`, BUG-05 |
| 25–32 | `Settings.dnsAndLocalhost`, `ApplePrograms.apple` (26, its own VM), `Settings.passiveAllows`, `passiveBlocks`, `blockMode`, `allowList`, `blockList` (31, 32) | |
| 33 | `Settings.missingList` | `withKnownIssue`, BUG-06 |
| 34–36 | `Profiles.addAndDelete` (34, 36), `switching` | |
| 37 | `SelfDefense.protects` | its own VM; only the protection of the application |
| 38–40 | `Settings.update`, `noIcon`, `noVirusTotal` | |
| 41, 45, 46 | `Rules.passive`, `browse`, `deleteAll` | |
| 42, 44, 48, 52 | `Menu.quit`, `disable`, `monitor`, `many` | |
| 43 | `Restarted.restart` | its own VM |
| 47, 49–51 | `Alerts.kids`, `udp`, `tcp`, `ipv6` | |
| 53 | `Uninstall.uninstall` | its own VM |
| 54 | `Alerts.newProgramWithOldDate` | `withKnownIssue`, BUG-07 |
| 55 | none | rows drawn over the header can be seen only in a screenshot; Accessibility does not show it, and text recognition is unreliable here |
| 56 | `Settings.texts` | `withKnownIssue`, BUG-08 |

## Why 07 and 37 had different results

- **07.** For empty fields and values that are not numbers LuLu showed an error in all runs. The failure in one of the earlier runs came from an extra step, `1abc`, which LuLu accepts as one hour. These are two separate tests.
- **37.** The protection of the application passed in two of the earlier runs; in another one the case was blocked. The run in which 07 failed also marked this case as FAIL, because of the extension, which root can kill. Whether LuLu should protect against that is not known, so the test does not cover it.

## What is done differently from the manual cases

- **A program of its own for each test**, with a random name, in `/tmp/viy-lulu`. The rules of LuLu are tied to the path, so the tests don't depend on each other. Spotlight does not index this folder, so BUG-07 does not get in the way.
- **A server in the VM itself**, at the address of its network card, instead of external sites. The internet is still used where the point is a name or an external address: 02, 05, 15, 17, 25, 26, 30, 31, 38; and 04 opens a VirusTotal page.
- **43 without a restart during the test.** The rule and the setting are made while the image `lulu-kept` is prepared. The VM shuts down then, and the test begins after it has started again.
- **53** does not check the state after a restart (the extension is finally gone only then).
- **54** takes a file with an old date: that way the bug appeared every time, and without it only when Spotlight was too slow.
- **26** has its own VM and uses `dig` and `host`: LuLu always asks about Apple's `curl` and `nc`. Without the permission for Apple programs, the services of macOS cause alerts too, at any time and over other windows.
- **48** connects to 1.1.1.1: a connection of the VM to itself did not appear in the list of Netiquette.
- **34** leaves out the name `../../evil`: LuLu silently turns it into `evil`, which is a separate bug.
- **38** also accepts "there is a new version": otherwise the test would fail once LuLu 4.7 is out.
- **49** checks that the packets arrive, not the log of LuLu.

## What `ViyTest` lacks

- **A restart of the VM** (`vm.restart()`): for 53 after the uninstall and for a direct check of 43.
- **Finding an element by a text inside it** (like `vm.dialog(containing:)`) for table rows and for windows of one application. Now rows are taken by number after a search.

Added during the work: `vm.chooseFile(_:)`, and a click on an icon in the menu bar (before, `click` said that there is no window there).

## What the VM showed

- `grant` gives the extension and the filter their permissions without help if the guest tools are up to date. The preparation of the image updates them.
- An alert for the VM's own IPv4 address does come. At the first such request macOS asks whether LuLu may look for devices on the network, and this question lies over the LuLu alert. The preparation answers it.
- After the first alert the next ones open with the details shown and fit on the screen.
- The macOS notice "Login Item Added" stays, also after a restart, and covers the search field in the rules. The preparation answers it.
- As long as the field for hours or minutes has a wrong value (`abc`, `-5`), LuLu does not let the cursor leave it (07). The test enters only one wrong value at a time.
- After a failed import LuLu does not open the rules window, after a successful one it does (24).
- A click in the middle of a wide radio button (`Once`) did nothing, and `viy` considered the button `Next` in a sheet higher than its window invisible. Both faults were in `ElementTree.visiblePoint` and are fixed.

## On the way to two clean runs

| Run | Failures | Cause and what was done |
|---|---|---|
| 1 | 25 | 14 were clicks beside a radio button and 2 a cropped sheet (fixed in `viy`), the rest were in the tests |
| 2 | 0 | |
| 3 | 1: 17 | the menu of a row did not open after the click |
| 4 | 2: 35, 44 | 35: the screen of the VM froze, and the guest tools stopped answering ([test-library.md](test-library.md)). 44: there was no alert for 20 s, the cause is not proven. The tests were not changed |
| 5 | 0 | |
| 6 | 1: 38 | the installation date of LuLu, see below |
| 7 | 1: 35 | the same; a separate VM for the profiles did not help and was dropped |
| 8, 9 | 0 | |

- **The menu of the rules filter is longer than the screen (10).** It opens so that its first items are above the edge of the screen, so at first the test typed the first word of the item. Now `click` itself scrolls the menu, and the test clicks the item as a person does: `views`, `search`, `edit` and `delete` passed on 2026-12-25.
- **Why the click on a menu is repeated (17).** The row and the button were in place, but the click was lost. It looks as if LuLu was rebuilding the list after the search at that moment. In the same way the welcome tip of LuLu takes the first click on the icon. `LuLu.open` waits 4 s for the menu item and clicks once more. If the menu does not open the second time either, the test fails.
- **The installation date (35, 38), apparently a new bug in LuLu.** LuLu reads the date of its own installation (`installTime`) once: when a program that is not from Apple and has no rule connects for the first time. A newly created profile does not have this date. If that profile is active at that moment, "Allow Already Installed Programs" has no effect until the extension is restarted, in Default too. LuLu asks even about itself when it checks for updates. The cause is taken from the code of 4.6.0 (`FilterDataProvider.m`, `dispatch_once`; `Preferences.m`), and the unnecessary alerts from LuLu itself were there in runs 6 and 7. There is no separate test for this. The profile tests first make one connection in Default.
