# Tests without AI (`ViyTest`): results

Date: 2026-12-24. Host: macOS 27.4, M1 Pro. Guests: 13.6 and 27.3.1 (model v1). Design: [../design/2026-12-23-test-library.md](../design/2026-12-23-test-library.md). How to write tests: [the guide](../guide/ui-tests.md), examples: [Examples](../../Examples/Tests/Examples).

## How it works

- Tests are ordinary Swift Testing and run on the host. `.vm(…)` makes a copy of the image, named `test-…`, runs it with its own `viy run`, and deletes it after the last test.
- Only one test VM runs on this Mac at a time: the other tests, also in other processes, wait for `run/tests.lock`.
- The `viy.json` of the copy records the process of the tests. When that process is gone, the VM switches itself off, and the next run deletes it. The library does not touch other VMs.
- An element is looked up anew each time. An incomplete list of elements never means "not there": the library reads again, and then says that there is no answer.
- After a failure the test gets a screenshot, the state, the elements and the events as attachments, with `network: true` also the connections, and with `record: true` a film.

## How macOS gives permissions

`vm.grant` and `vm.revoke` go by what is on the screen now, because the password, for example, is not asked for every time.

| | 13.6 | 27.3.1 |
|---|---|---|
| Full Disk Access: the way to the list | the link opens it | the link leads to "Privacy & Security", then an item in the list |
| Is the application in it | yes, if it has tried to read something protected | no, it is added with "Add" and by choosing the file |
| Turning it on | the switch, the password | "Bypass System Protections", three confirmations "OK", "Turn On Full Disk Access", the password |
| The application is already running | "Later" | "Quit Later" |
| Accessibility | the same kind of list | "System & App Protection Override": "Add", "Override System Protections", five confirmations, "Allow…", the password |
| Taking Accessibility away | the switch | "Details" → "Remove Access", the password |

On 13.6 the switch shows the wanted state before macOS has agreed, so the result is checked in a window that is opened anew. On other versions `grant` says at once that it does not know the way.

## Checked

| | 13.6 | 27.3.1 |
|---|---|---|
| The examples (`Examples`, 12 tests), a series | 20 of 20 | 19 of 20: the first run did not pass, then 19 in a row |
| `grant`/`revoke` of Full Disk Access: the application really reads a protected file, and afterwards does not | yes | yes |
| `grant`/`revoke` of Accessibility | yes | yes |
| A test for 27 only | skipped | run |
| Several files on one VM: one copy, no overlap, the others pass after a failure | yes | only in the examples |
| A failure shows the right line and all files of the report | yes | yes |
| `fresh: .eachTest` gives each test a new VM | yes | not checked |
| `keepOnFailure` keeps the VM, and `viy start` goes on from the place of the failure | yes | not checked |
| A film in the report of a failure | yes | not checked |
| The test process is killed (`kill -9`) | the VM switched off within 2 s, the next run deleted it | not checked |
| Interrupted, as when a job is cancelled (SIGINT) | switched off within 1 s, exit code 130 | not checked |
| Both places for VMs are taken | waits, then goes on; does not touch the VMs of others; after `VIY_TEST_WAIT` it explains what is wrong | not checked |
| The screen of the Mac is locked | works | works |

Unit tests: Guest 57, Shared 22, Host 225.

2026-12-25, after everything was merged: 12 of 12 examples on 13.6 and on 27.3.1. `agent.txt` live: in a test on 14.6.1 the guest tools were stopped (`kill -STOP`), the test failed, and the report shows that the process is stopped and has been silent for 17 s; the same command works on 13.6, 15.6.1, 26.6.2 and 27.3.1.

**Not checked:** a real CI runner (cancelling was checked only with a signal); another Mac; the Keychain from a job; whether macOS asks for permission when tests from Xcode take VMs from an external disk.

**The condition of the design, "20 times in a row", is not fully met on 27.3.1:** in the first run one click was lost. Probe had just opened, the text reached the field, but the checkbox did not change. The disk was slow at that time. It could not be reproduced: 240 clicks on 27.3.1, 60 of them right after the start, all arrived, but by then on a fast disk. The cause is not known. The library does not repeat a click by itself, because a second one could clear the checkbox or press a button twice.

## Found

- **An external disk becomes slow when the display of the Mac goes off.** The external disk read ~70 MB/s, and VMs started in 62–66 s (13.6) and 116–132 s (27.3.1) instead of 14 and 49 s. This coincided with the display going off (23:42). When the display was turned on, the runs of the examples became faster again: 13.6 from 355 to 118 s, 27.3.1 from 780 to 290 s. The internal disk was fast all the time. For CI it is better to keep the images on the internal disk or not to let the display go off.
- A slow disk like this shows the unstable places. The first start of TextEdit on 27.3.1 waited for the disk for almost a minute and did not answer. So the time while an application is silent or answers slowly is not taken from `within` (but no more than 30 s a step), and `launch` waits until the application begins to answer.
- Reading the elements of one application takes about 50 ms, so frequent checks cost nothing.
- **Films broke (`-16341`).** Frames arrive unevenly, and the encoder reordered them; a file that is written in fragments does not survive that: 29 of 40 broke in a trial. Without reordering, 0 of 40. `viy record` had the same fault.
- **The guest remembered DNS answers** after the rules had changed: `dscacheutil -flushcache` does nothing without root. Now every change of the network asks `viy-guest-daemon` to flush the cache. This needs new guest tools.
- An application installed right before the shutdown stays on the disk, but macOS does not know its identifier yet. Copies of prepared images register `/Applications` again.
- If the test process is killed (`kill -9`) or interrupted (Ctrl-C, cancelling), the VM switches off within 1–2 s.
- **macOS does not let a saved state be resumed while the screen of the Mac is locked** (`permission denied`). An ordinary start still works. So on CI `keepOnFailure` keeps the VM, but it can be resumed only when the screen is unlocked.
- **A field has the focus a little earlier than its window takes keys.** Then the whole text or its beginning is lost: in the first long series this was 2 failures in 18 runs (`/Applications/Probe.app` became `ons/Probe.app`). Now `type` looks at what has arrived and types once more if needed. There is a line about it in the output, because the application itself may also be the cause. There is no second try for `append: true` and for text with Return.
- `.first` takes the front window as it is at that moment. When a second window opens late, the next steps are already about that one. The TextEdit examples now open one document, not two.
- **Now and then the whole screen of a VM freezes.** Three times in the night of 2026-12-25, each time with the display of the Mac off and locked: at 00:05 on 13.6 (`viy-e2e commands`), at 04:00 on 27.3.1 (LuLu, TC-35) and at 07:31 on 27.3.1 (`viy-e2e permissions`, right after the password in System Settings). In the screenshot the clock in the menu bar is behind: by at least 15 s, by 1 min and by 2 min. In the last two cases the guest tools stopped answering `windows.list` and `elements.get`, although the connection held (`ping` is answered by a separate thread); in the first case they were not asked. Nobody waited longer than two minutes; the VM was deleted.
  - Ruled out: sleep of the Mac, its disk, the second VM, the filter of LuLu (it was not there the first time) and the step itself (14 repetitions on 27.3.1 and 15 on 26.6.2 were clean). The log of the Mac for these seconds has neither errors of the graphics card nor an event common to the last two cases. **The cause is unknown.**
  - The error now advises to look at the clock and to restart the VM, and the ViyTest report has `agent.txt`: the stacks of the guest tools, WindowServer, launchservicesd and tccd, including the kernel, and how long ago each thread last ran. It relies on commands run as root; whether they work on a frozen VM is not checked.
