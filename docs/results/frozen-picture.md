# A picture that stands still

Date: 2026-12-26. Host: macOS 27.4, M1 Pro. Guests: 13.6, 14.6.1, 15.6.1, 26.6.2, 27.3.1, one VM at a time.

Four times in two days the picture of a VM stood still while macOS in it went on, from 5 seconds to 2 minutes:
[live checks](live-checks.md), [test library](test-library.md). Nobody knows why, and nobody could bring it about. So ViyVM watches for it
now, says so, and keeps what may tell the cause: [guide](../guide/command-line.md#when-the-picture-stands-still).

**It has not come by itself since.** All that follows was seen with pictures that were stopped on purpose.

## How it is noticed

Five times a second the runner looks at the surface that the window of the VM shows. A new picture lies in another surface, or in the same
one with a higher seed; two of them take turns. The guest tools switch on a clock with seconds, so the first idea was: no new picture for
some seconds, then it stands still. That would have cried wolf:

| Screen of the VM | New pictures |
|---|---|
| Desktop, clock with seconds, 13.6 and 27.3.1 | one each 1.00 to 1.02 s |
| Desktop, clock without seconds, 13.6 | none for 22.5 s |
| Preview in full screen, 13.6 | none for 20 s |
| Preview in full screen, 27.3.1 | none in the last 6 of 10 s |
| Display of the VM off, both | there is no surface at all |

So after 2 seconds without a new picture the guest tools are asked to draw something, and its picture has to arrive within 3 seconds. What
they draw is a window of one point in the corner for 0.1 s, so transparent that a color changes by one or two of 255. Tried in a small
program before that:

| | 13.6 | 27.3.1 |
|---|---|---|
| Until the picture came | 56 to 78 ms | 8 to 54 ms |
| Over an application in full screen | yes | yes |
| Shown for 0 ms instead of 20 or 100 | 1 of 4 never came | not tried |

As long as nothing changes on the screen, the question is repeated every 5 seconds. When the guest tools say that nobody could see it,
because the display there is off, the screen is locked or somebody else is logged in, nothing is concluded. The same holds for older guest
tools, and when no user is logged in.

In two of the four cases the guest tools had fallen silent too. No answer within 3 seconds counts only where the clock had given a new
picture at least every 1.5 seconds before that, for 5 seconds or more: such a screen should have gone on changing.

## What is kept

In `vms/<name>/frozen/<time>`, and in `frozen` beside `vms` after the VM is deleted:

| File | What |
|---|---|
| `about.txt` | What was noticed and when; versions; whether this Mac was locked, its display on, the window of the VM shown |
| `screen.png` | The picture that stands still |
| `runner.txt`, `vm.txt`, `graphics-<pid>.txt` | One second of the stacks of the runner, of the process of the VM, and of each process on this Mac that draws for it (`ParavirtualizedGraphicsGPUTask`) |
| `processes.txt` | Load, swap and memory pressure of this Mac; state, time and memory of these processes |
| `mac.log` | What macOS here logged about them in the last minute, with the starts of new graphics processes, and what its kernel said about graphics: nothing at all in the 24 hours before this |
| `guest.txt` | One second of the stacks of `WindowServer`, the guest tools, `launchservicesd` and `tccd` in the VM, also in the kernel |

A set has 2 to 4 MB. The part of this Mac took 1 to 6 seconds, that of the VM 8 to 15. Once it was 44 and 58, while another build kept the
disk busy; the stacks of the VM and of its graphics were there after 8 seconds then too. Whoever stops or saves the VM meanwhile waits for
the part of this Mac, up to 10 seconds.

Which processes belong to a VM is asked from `launchd`: `launchctl print pid/<runner>` names the process of the VM, and the same for that
one names those that draw. No root is needed for any of it. The first graphics process that the VM starts after a login is that of its
window server: of those that were there on 13.6 only stopping this one stopped the picture.

## How to read it

Two kinds of standstill could be brought about: `kill -STOP` for the graphics processes of the VM on this Mac, and the same for
`WindowServer` in the VM. They look different:

| | All is well | Graphics on this Mac stopped | `WindowServer` in the VM stopped |
|---|---|---|---|
| `vm.txt`: samples in which a `PGFifoThread` waits in `-[_PGDevice waitStamp:waitingFIFO:]` | 0 to 2 of 408 to 690 | all, in two of the threads | none |
| `guest.txt`, `WindowServer` | | runs, and asks `can_update` again and again | `(suspended)` |
| Guest tools | answer | answer | are silent |

So when the VM waits in `waitStamp` all the time, look on this Mac first: which of the graphics processes is stuck, and `mac.log`.
Otherwise look in the VM: `guest.txt` tells where its window server waits, and on macOS 27 also how long ago each thread ran last.

## Tried on VMs

With `viy-e2e frozen` on copies of the images `next-<version>-ax`, whose guest tools were updated first. "Told after" counts from the
last picture, as `viy state` first said it; the scenario asks now and then only, so some of the time is its own.

| | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| Desktop left alone, nothing told | 10 min | 30 s | 30 s | 30 s | 10 min |
| Clock without seconds, open menu, nothing told | 15 s each | 15 s each | 15 s each | 15 s each | 15 s each |
| Preview in full screen, nothing told | 5 min | 15 s | 15 s | 15 s | 5 min |
| Gone on from a saved state, nothing told | 15 s | 15 s | 15 s | 15 s | 15 s |
| Display off, locked screen, login window, nothing told | 15 s each | 15 s each | 15 s each | 15 s each | 15 s each |
| `WindowServer` in the VM stopped, told after | 8.3 to 9.1 s | 8.5 s | 8.5 to 16.4 s | 9.1 to 16.5 s | 8.3 to 9.0 s |
| Graphics stopped in full screen, told after | 8.2 s | 8.2 s | 8.2 s | 8.0 s | 7.9 to 8.2 s |
| Graphics stopped after a saved state, told after | 5.4 to 8.1 s | 8.1 s | 8.1 to 13.2 s | 12.9 s | 8.0 s |

Each time everything named above was kept, also after the VM was deleted, and the end was noticed. By hand on 13.6: with the graphics
stopped for 25 s it was told after 5.2 s and over after 25.4 s; `viy state`, `viy screenshot` and `--json` told the age. An application that
takes the whole display for itself, as games do, gave no false alarm on 13.6 and 27.3.1 either.

**Seen on the way**

- Once the menu bar of 26.6.2 never came after the login, and so no clock. Then a stopped `WindowServer` was not told within 40 s, as the
  rule has it: a guest that is silent counts only where the clock had been ticking. The next three times the menu bar was there. It had
  stayed empty once before, in an image build.
- The scenario itself failed several times because macOS moved its windows during a rest: Control Center after a restart, full screen on
  14.6.1, the locked screen on 15.6.1 and 27.3.1, the corner for a quick note after a saved state on 15.6.1 and 26.6.2. It waits
  for them now, or lets macOS change its windows where it does so by itself.
- On 13.6 `screen` and `input` passed too. `saved` failed 2 times of 5: after going on from the saved state the guest tools stayed silent,
  both parts stuck in the kernel (`U` in `ps`). That fault was known before. Saved and gone on 50 times each, in turns of 25, it came 2 times
  with this change and once without it. So it is there without the change, but so few cases do not prove that the change leaves it as rare as
  it was.

## What was not checked

- A picture that stopped by itself. Whether it looks like one of the two kinds above is not known.
- An update of macOS. The login window and restarts were seen, the screens of the installer were not.
- This Mac locked or with its display off, as in three of the four cases. It was unlocked with the display on all the time.
- The window of the VM shown or minimized; it was hidden. A VM with a Retina screen.
- A pause: a VM can't be paused by itself, only saved. While this Mac sleeps the time does not count, but that was only tried in unit tests.
- `wait` for a screen that is still says yes for a picture that stands still. That was not changed.
