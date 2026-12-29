# Live checks of tests and features for agents

Date: 2026-12-25 and 26. Host: macOS 27.4, M1 Pro. Guests: 13.6, 14.6.1, 15.6.1, 26.6.2 and 27.3.1, all of the v1 hardware model: copies of
older images with the new guest tools.

Twelve features were made at the same time, each in a branch of its own and checked there by unit tests only. This is what the checks on
real VMs showed after all of them had been put together.

## Scenarios on VMs

`viy-e2e`, on images that lie on an external SSD. Two VMs ran at the same time for most of the time, some of them of other work on this Mac,
and so did builds. The numbers are seconds, with the start of the VM; (2) means that it ran twice, because it had found a fault or the code
had changed since; the last run passed each time. The new scenarios ran on all five versions, the older ones at least on the oldest and the
newest.

| | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| `refresh-tools` | 50 (8) | 69 (6) | 109 (5) | 99 (5) | 131 (11) |
| `updates beta` |  | 100 (2) | 161 | 61 | 105 |
| `updates release` |  | 232 (2) | 182 | 71 | 105 |
| `journal` | 28 | 44 | 43 | 49 | 70 |
| `conditions` | 239 (4) | 298 (2) | 298 (3) | 332 (2) | 351 (8) |
| `system` | 275 (3) | 290 (3) | 269 | 286 | 322 (6) |
| `usage` | 32 | 46 | 47 | 52 | 164 |
| `doctor` | 13 | 26 | 27 | 31 | 53 |
| `policy` | 39 | 56 | 54 | 59 | 59 (2) |
| `ready` | 125 (2) | 248 | 235 | 203 | 317 (3) |
| `make-test` | 67 (3) | 82 | 85 | 92 | 135 (3) |
| `macs` | 87 (3) | 71 | 77 | 91 | 85 (3) |
| `tools` | 47 (4) | 75 (2) | 78 (2) | 69 (3) | 77 (3) |
| `elements` | 32 (3) |  |  | 53 | 55 (3) |
| `sight` | 69 (2) |  |  | 99 | 105 (2) |
| `textedit` | 27 (2) |  |  | 44 | 46 (2) |
| `input` | 44 (3) | 62 | 64 | 67 | 69 (2) |
| `waits` | 214 (4) |  |  | 70 | 139 (3) |
| `work` | 36 |  |  | 63 | 67 |
| `commands` | 90 |  |  |  | 118 |
| `window` | 41 |  |  |  | 60 |
| `screen` | 33 |  |  |  | 62 |
| `credentials` | 49 |  |  |  | 101 |
| `permissions` | 284 (2) |  |  |  | 520 |
| `network` | 91 (2) |  |  |  | 130 (2) |
| `saved` | 109 (3) |  |  |  | 149 |
| `mouse` | 32 (8) | 44 (2) | 46 (2) | 48 (2) | 53 (2) |

The last runs of `waits` on 13.6 and 27.3.1 met a load of up to 250 from other work on this Mac; without it they took 50 and 85 seconds.
`updates` only looks and installs nothing. `test-runs` and `test-macs` need two versions at once and ran on 13.6 and 15.6.1: 387 (2) and 168
(2).

macOS lets nothing go on from a saved state while the screen of the Mac is locked, and it was locked for the whole night. So everything that
goes on from a saved state ran on the next day, with the screen unlocked and the last guest tools.

The tests of `Examples`, which use every part of the two test libraries, ran with `viy test` on all five versions, each time with one
report:

| | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| Swift: 25 tests | 8 min 1 s | 10 min 51 s | 11 min 11 s | 12 min 46 s | 15 min 17 s |
| Python: 29 tests | 7 min 39 s | 10 min 57 s | 12 min 24 s | 13 min 38 s | 14 min 23 s |

Everything passed, with one exception: an example in Swift asked macOS 13.6 for a time zone that it calls otherwise. It was corrected and
passed after that. On each version one or two tests are skipped: updating with Sparkle needs files that are not in the repository, see
below, and one is only for macOS 27.

What had failed before:

- `conditions`: the text size and the contrast could not be set by a command, the space was not held after a hard switch-off, and settings
  were lost at a stop; see below for each. On 13.6 the clock was 2 seconds behind after the time zone had been changed, and the scenario now
  allows 5.
- `system`: macOS changed the system by itself, and `dscl` failed once in a while. At the end the scenario expected that a removal takes a
  user away, which macOS does not allow; see below. On 14.6.1 the applications of macOS, opened by the scenario, made two folders whose
  names say nothing of Apple; both are left out now.
- `policy` on 27.3.1: an answer could not be taken back.
- `make-test` on 27.3.1: the application was opened by its name right after it had been copied, and macOS did not know it yet. Tests made
  from the work of an agent now name its path. Then the test left out the conditions that the agent had set; it has them now.
- `make-test` on 13.6: macOS chose another ViyVM.app for the test, an older build that also lay on this Mac. The scenario now names its own.
- `macs`: launchd took no job from the external disk, and a command after a broken connection went to the closed one.
- `test-macs`: the VM of the other Mac hung at its start, see *VMs on another Mac*. It passed after that with the other home on the startup
  disk, about which macOS does not ask.
- `test-runs`: all examples had passed on two versions, in 20 minutes, and then the scenario refused a test that had needed less than 0.2
  seconds. Its other parts, tests that fail, crash, are stopped or killed, ran after that with some of the examples.
- `waits` on 27.3.1, once: Ctrl+C did not end an endless loop in Terminal. That is zsh itself: on this Mac, without any VM, the same loop
  went on after Ctrl+C in 2 of 300 tries. The scenario starts one program instead now, which ended in all of 300.
- `updates` on 14.6.1: Apple had no beta of macOS 14 on that day. The scenario now takes the one of the newest macOS then.
- The examples, on 13.6: one expected that an installer quits the old version, which it does not; one could not replace an application of
  root, see below; and one asked for the time zone Europe/Kyiv, which this macOS calls Europe/Kiev.

## What the VMs showed

### Settings that were lost at a stop

cfprefsd says that a setting is written, and puts it on the disk up to ten seconds later. A shutdown does not wait for that. A setting that
was written right before `viy stop` was gone after the next start in one of two tries, and `viy conditions --reset --restart` came back in
German. When cfprefsd is asked to end, it writes everything first. The guest tools now do that before each shutdown and restart.

On 27.3.1 that was not enough a few seconds after a login. In about one of four restarts cfprefsd ended, and the disk still had the old
language. What it is that makes it forget was not found: with macOS at rest none of 20 settings was lost, and none of 4 when the clock was
set back in between. So the guest tools read what they have changed once more: a new cfprefsd knows only what is on the disk. When it is not
there they write it again.

### Files that a hard switch-off takes away

After `fsync` a new file of the guest was gone in two of three rounds when the VM was switched off with `--force` a second later; after
`F_FULLFSYNC` it stayed in three of three. The space that is held, the marks of the system and the first values of conditions are written
with the second one.

### A saved start that was slower than a boot

On 13.6 a copy went on from the saved desktop after 12.8 seconds, and a boot took 11.4. macOS reads the file of the state in small pieces,
and that is slow from an external disk. With the file in memory already the same took 3.2 seconds, and reading it as a whole 2.6. The runner
now reads the file ahead of macOS. With the last code, five copies on each version, in seconds:

| | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| a boot | 12.4 | 36.9 | 27.8 | 28.4 | 30.8 |
| from the saved desktop, half of the copies within | 6.7 | 7.9 | 8.5 | 8.0 | 8.8 |
| the slowest copy | 6.9 | 8.9 | 9.0 | 8.1 | 9.0 |

### An answer that could not be taken back

"Until the machine stops" was only in the memory of the runner. Setting the rule to `ask` again, or to `deny` and back, did not end it. The
scenario `policy` found it, because after such a change no question came. The answers are in the file with the rules now, where a person
sees them, and a new rule for a kind ends those about it.

### Contrast, motion, transparency and text size

On macOS 14 to 27 nobody but System Settings may write `com.apple.universalaccess`: a value written by a program is refused, or stays in the
file and no application notices it. So ViyVM moves the switches in System Settings, as a person does. The text size of all applications is
`FontSizeCategory`, a slider with 15 places; four of them have a word in ViyVM. macOS 13 has no such slider, and `viy conditions` says so.

Up to macOS 26 more contrast also switches on less transparency, and that stays on when the contrast goes back. A reset now takes back both.
This came out when all values were set one after another on 15.6.1: the scenario had always set the two together. macOS 27.3.1 leaves the
transparency alone.

### What macOS does by itself

A list of what an installer changed is worth little when macOS is in it. In 90 seconds in which nobody did anything, 13.6 made ten changes,
15.6.1 none and 27.3.1 one. After opening about 45 of its own applications there were 19 to 21 on each version. A restart of 27.3.1 made a
colour profile for the display. All of them are left out now, each with its reason, and `viy system mark` says what is left out.

`dscl` failed with -14071 for the users or the groups when a mark was made in the first second after the login of 27.3.1: 2 of 4 marks, and
one of 500 calls in a check of its own. The second try half a second later was always good, and the guest tools now make it.

XProtect of 13.6 takes five of 128 certificates out of `/private/etc/ssl/cert.pem` in the first minutes of each new copy, and keeps the old
list beside it. That was told as a change of whatever was installed meanwhile. It is left out now, but only when the file beside it is the
old list; any other change of this file is told.

### A user that root may not delete

A user that the made-up installer had added was still there after its removal, and `viy system changes` said so. It was right. On all five
versions macOS asks a person before a user is deleted, and for what the guest tools start nobody can be asked: `dscl`, `sysadminctl` and
also the script of a package that `installer` runs fail with `eDSPermissionError`, as root. The same package opened on the screen of 27.3.1
asked "Installer would like to administer your computer", and after *Allow* the user was gone. The guides say now how to check such a
removal, and the scenario expects that this user is told.

### Software Update in four versions

How the panel looks was read before only on 27.4, and the panels of 14 to 26 were assumed to be the same. They were looked at in 14.6.1,
15.6.1, 26.6.2 and 27.3.1, in the release channel, in the beta of their own macOS and in that of macOS 27.

- 14.6.1 shows macOS 27 first, and its own 14.8.10 only behind "More Info…". That is a link at the end of a sentence, and Accessibility
  can't press it, so `viy update install` would have found no button. It now clicks where the link is.
- Safari has an "Update Now" of its own in 14 to 26. While macOS downloads it is the only one, and `viy` would have pressed it. A button now
  counts only inside of the offer that it belongs to.
- Without an account all four are offered macOS 27.4 Beta (26D5036l) in the channel of macOS 27: 18.8 GB for 14 to 26, 5.1 GB for 27.3.1.
  The betas of their own: none for 14 on that day, 15.8.6 with 15.6 GB, 26.7.6 with 18.5 GB.

The panels are now the samples of the unit tests; three of these fail without the change.

### A whole update to a beta

With the consent of the owner one VM went from 27.3.1 to macOS 27.4 Beta (26D5036l), without an Apple Account, with `viy update channel` and
`viy update install`:

| Since the beginning | What was there |
|---|---|
| 0 s | "Update Now" is pressed. System Settings itself asks for the password, and it is typed. No license is shown, only a link to it |
| 18 s | the download begins: 5.18 GB, up to 29 MB/s |
| 7 min | 98 %, "About 5 minutes remaining", and so it stays: macOS checks each of its files and patches the rest, on an external SSD |
| 58 min | "Installing Update…" and a note that the Mac will restart in 60 seconds |
| 59 min | it restarts by itself; nobody had to press for it |
| 62 min | the new version answers |
| 63 min | its desktop; login, Accessibility and commands as root work as before |

Then in the VM with 27.4: elements, clicks by name, pasted text in Ukrainian, copies in both directions, the conditions, and going on from a
saved state twice, after which the clock was right. This showed five things, all corrected:

- `viy update wait` wrote nothing into a file or a pipe until its end. This held for all long commands.
- On 27.3.1 the time that is left stands in the name of the progress bar, and was not shown.
- For 51 minutes nothing changed, so nothing was said. Now there is a line at least every five minutes, and the limit without any change is
  four hours, not two.
- "Installed" was said 13 seconds too early: the login still went on under a window with a progress bar, which takes the clicks.
- The VM is in the release channel afterwards. One minute after the login a service of macOS "clears out MobileAsset preference overrides",
  which are the channel. `viy update status` and the guide say so now. An ordinary restart leaves the channel as it is.

macOS made a folder `/Users/Shared/Relocated Items`. In it is one file of its own, `/etc/ssh.system_default`, and nothing that ViyVM had put
into the system.

### An image of the updated VM

`viy image make` made an image of it, twice, because an unsaved document in TextEdit had been left in the first one and kept TextEdit from
quitting. These scenarios ran on copies of it, in seconds: `tools` 72 (8), `elements` 67, `input` 75 (2), `textedit` 49, `conditions` 408,
`saved` 146 (3), `system` 314, `permissions` 535 (2), `refresh-tools` 122 (2), `mouse` 53 (2).

`tools` and `saved` had failed before:

- `saved` looked for the words "and more" in the copy, to show that it went on from its own moment, and a notification of macOS says them
  too. It types other words now, and first makes sure that they can be seen at all.
- `tools` had expected that a window which is pulled smaller with the mouse is told once. Once in five runs, in the first VM after the image
  was made, TextEdit could not keep up: the window rested on its way for more than 0.15 s, and both parts were told. The scenario accepts
  this now when one part begins where the other ended, and still refuses a change that is told twice.

### A notification that could not be clicked

macOS 27.4 showed "See what's new in macOS 27" over an empty desktop, and no part of it could be clicked by name: "its window is not on the
screen". A notification lies in a clear window over the whole screen, and ViyVM left all such windows out when it looked for what covers an
element, also when it is the window of the element itself. With a window of an application behind it nothing was wrong.
It was so in `viy input`, for agents and in both test libraries.

It was looked at in all versions with a notification that macOS shows about a new background item. Before the change it was refused on 13.6
and 14.6.1. Now it was closed by the name of its *Close* button on 14.6.1, 27.3.1 and 27.4, where Accessibility has this button while the
pointer is over the notification. On 13.6, 15.6.1 and 26.6.2 only the eye sees that button. There a click on the title, by its name, opened
System Settings, and on the last two a click at the cross in the corner closed the notification.

### A mouse that did nothing

In one VM with macOS 13.6 no click arrived, from its start on: the pointer stayed where macOS had put it, and `viy` said "Done". All the
rest worked, and the logs of the runner and of the process of the VM do not differ from those of a VM that works.

It came again while copies of 13.6 were started in a loop, and that VM stayed on. Its keyboard worked, but macOS had no mouse at all:
`hidutil list` showed the *Virtual Keyboard* and no *Virtual Trackpad*. A service of macOS makes both at the start,
AppleVirtualPlatformHIDBridge, each over a link of its own to the window server. Here the first link broke 4 ms after it had been made:
"IOHIDEventSystemServer died. Reestablishing connection." The service linked itself again and made the keyboard, but never the mouse. A
start where all is well has no such line. 1,080 moves within 125 seconds had no effect. Then the service was started anew with `launchctl
kickstart -k`: 0.3 s later both were there, and the mouse moved.

This was so in 3 of about 175 starts of 13.6, and not seen on a later macOS. ViyVM now moves the mouse a little whenever the guest tools
call in, and starts the service anew when nothing moves for 5 seconds. In one of the three it did so by itself. A start needs 0.02 to 0.1 s
more for it. The new scenario `mouse` stops the service in a running VM, where the mouse then stands still in the same way.

At first ViyVM did it with `launchctl kickstart -k` too, and the scenario passed on 13.6 and failed on the five later versions: macOS
refuses that there for its own services, "Operation not permitted while System Integrity Protection is engaged". Killed, the service was
there again within 0.04 s on 14.6.1 to 27.4, and within 1.9 s on 13.6. But what launchd has started less than ten seconds ago it starts
again only when those are over: 10.1 s on 13.6, 14.6.1, 26.6.2 and 27.4. With `launchctl kickstart` right after it, which is allowed, it
takes 0.03 s. So now the service is killed and launchd is told to start it; with that `mouse` passed on all six versions, in 32 to 53
seconds.

### A closed window that counted as hidden

`tools` failed on 26.6.2: after Cmd+W no `window.closed` came within 6 seconds. That was no accident. Of 12 windows of TextEdit that were
closed there, all 12 were told as `window.hidden`, and `window.closed` came only when the next document was opened, 13 to 27 seconds later,
and not at all for the last one. macOS 26 lets a window shrink and fade when it closes, and TextEdit gives it back only with the next event
it gets; one move of the mouse was enough. On the other five versions such a window is gone at once.

The window server does not tell a window that was closed from one that is minimized or hidden. The application does: a closed one is no
longer in the list that it gives to Accessibility. So the guest tools ask it 0.4, 1 and 3 seconds after a window has left the screen, if it
still lives and is not on another desktop. On 26.6.2 `window.closed` then came 0.4 seconds after `window.hidden`, 6 times out of 6. `tools`
now minimizes a window and hides the application as well, and neither may count as closed. It passes on all six versions.

### A menu that took the focus

The check with the old guest tools opened the menu *File* of Finder by its name, and then could not find *New Finder Window* in it. With the
new ones it was the same, but only on 13.6. That menu holds a row of tags beside its items. Accessibility of macOS 13 takes such a menu for
a window with the focus, in which there is nothing but the tags. So ViyVM read this window, and not the menu. Now the window beneath it
keeps the focus, and the menu is read like any other that lies above it. 14.6.1, 15.6.1, 26.6.2 and 27.3.1 never had the fault. `waits`
chooses two items in this menu now, without a window of Finder and with one. It passes on 13.6 and 27.3.1.

### A picture that stood still

`input` failed once on 13.6, because no context menu could be seen for 5 seconds after a right click on the desktop. The menu was there: the
events and the window list had it. But the picture of the screen stood still, and so did the clock in it. The same was seen three times
before, always with the Mac locked and its display off; this time it was unlocked and the display was on. One second earlier macOS had
started another process for the graphics of this VM, and that took 2.3 seconds to its first work, while another VM was starting. Whether
this is the cause is not known. It did not come again: not in four minutes in which this menu was opened and closed all the time, with all
unit tests running beside it for one of them, and not with the first context menu of nine fresh copies. The clock in the menu bar shows
seconds, so a new picture comes about each second; no two of them were 1.6 seconds apart or more. It is not solved.

### The clock of macOS 13 after a short pause

`saved` failed once on 13.6: the clock was right after the pause, and 27.6 seconds late four seconds later. macOS had put it back. Its time
service counts by itself, and that count stood still during the pause. When Apple's push service then tells it the time to within 35
seconds, it trusts its own count more if the pause was shorter, and asks the network only about ten minutes later. The guest tools now listen for changes of the clock and take back the one that is late by the length of the pause again.

This was seen at work: in the first of eight pauses, 22 seconds long, macOS put the clock back five times within 50 ms, each time it was set
right again, and then macOS left it. After all eight pauses the clock was right in each of the 176 looks at it, to 0.1 s. Then a small
program in the VM set the clock back by exactly the length of a pause: it was right again at the next look. Set back by 100 seconds, or
forward by 3, it stayed so. `saved` watches the clock for eight seconds more now, and passes. 14.6.1, 15.6.1, 26.6.2 and 27.4 did not put
their clocks back after two such pauses each.

### VMs on another Mac

The runner of a VM on another Mac is started there through launchd, so that it stays when the connection ends. launchd takes no job file
from an external disk, because such disks are mounted without owners. The file is now in the temporary folder of the user. All of this ran
on one Mac with a stand-in for `ssh`, which starts the same command here.

In the night to the 26th the same start hung. macOS asks at the screen before a program reads an external disk. A program that a person
starts in Terminal has the permission of Terminal, but one that launchd starts needs its own, as ViyVM. The screen was locked, `open` did
not return, and after 11 minutes `viy` said only that it did not end as it should. The scenario `macs` had passed on all five versions
before that, so the permission was there then; what took it away was not found. `viy` now tries whether the folder with the VMs opens, and
says after 5 to 15 seconds what macOS waits for. `viy macs` does not call a Mac ready where this is so, and `viy test` leaves it out and
says why. The same helps a CI agent, which launchd starts too. After a refusal the list of VMs was simply empty; that is told now as well.
Tried with the real question of macOS, behind the locked screen: the messages came, and no process stayed.

### Versions of an application in a disk image

`AppVersions` opens a `.dmg` on the Mac, and did it beside the images. There macOS answered "Permission denied", because the images lay on
an external disk: on an APFS disk that ignores owners nothing can be mounted. It is mounted in the temporary folder now. A test makes such a
disk and fails without the change.

### Time zones that could not be set

`viy conditions --time-zone UTC` failed on every version, and so did Asia/Kolkata and Etc/GMT+5: `systemsetup` refuses names that are not in
its own list, and the second way wrote into a folder where not even root may write. The scenario had set only Europe/Kyiv, which is in the
list. The link is made beside `/etc/localtime` now; seven zones were set on 13.6, 14.6.1, 26.6.2 and 27.3.1. One that `systemsetup` refuses
stays over a restart: seen on 13.6, 15.6.1 and 27.3.1.

### An application that a package has put there

A user may write into `/Applications`, and still can't rename a folder of root in it: "Permission denied" on 13.6. So the test libraries
could not install anything over an application that had come in a `.pkg`. They hand it over to the user first now. The tests of updates
found this, and also that an installer does not quit the old version: it runs on, and `launch` only brings it to the front. The guide tells
that now.

### macOS 27 after the login

After the first login of a new copy 27.3.1 worked for itself for 370 seconds, most of the time with most of the processors: it goes through
all applications for Siri and Shortcuts. After the second start of the same VM it took 80 seconds. The images had been shut down before the
first of the two was over, so every copy did it again. An image is now closed only when macOS has nothing to do any more.

### Commands that a made test left out

`viy make-test` leaves out commands of the agent that only look, such as `ls` or `sw_vers`. Some that change something were taken for such:
`env` with a program, `date` and `hostname` with a value, `sysctl -w`, `sort -o` and the like. This was found by reading; a test names them
all.

### Words that were not heard

`expectSystem(…, allowing:)` of ViyTest without `nothingElse: true` checked nothing of what was allowed, and said nothing. It is an error
now, as in viytest.

### A test made from the work of an agent

Claude Sonnet 5.5 got five questions about the small application of `Examples` on 27.3.1: what its installer changes, whether it saves only
with a name, what "Save later" does, how it looks in German, dark and with large text, and what a removal leaves. At the end it should make
a test of the second. It needed 2 min 21 s, 29 requests to the model and $0.32. No call of a tool failed, and all seven clicks went by
element; four commands ended with a code other than 0, which it had expected. Its answers were right.

Three commands of the test had run as root, and the libraries could not do that: the test ran them as the user, with a comment above each.
`installer` without root installs nothing, and behind a pipe nobody notices. `vm.run(…, asRoot: true)` is there now, `as_root=True` in
Python, and a made test uses it. Made anew from the same journal, the test passed in a fresh VM of 27.3.1 in 47 seconds, without a change by
hand.

### How many requests a run had

`viy usage` said "about 12 requests" for that run, and with calls of ViyVM there had been 26. The journal does not know which calls the
model sent together: calls within 1.5 seconds of each other counted as one request. That fitted the two runs from which the number came, but
this model answers in a second. The limit is now half of the pause that is usual in the run, between 0.4 and 1.5 seconds:

| Conversation | Model | Real | 1.5 s | Half of the usual pause |
|---|---|---|---|---|
| This one | Sonnet 5.5 | 26 | 11 | 27 |
| The two of 25 December | Sonnet 5.6 | 81, 62 | 83, 63 | 84, 68 |
| Five earlier ones | Sonnet 5.6 | 285, 241, 285, 50, 267 | 279, 236, 269, 49, 267 | 281, 236, 273, 49, 267 |

The times are from transcripts of Claude Code. With `--transcript` the command takes the real number from there.

### Data of applications in a sandbox

The applications with which updates had been tried were made here. macOS treats those of other makers in another way. This was seen with
TextEdit, and with two changed copies of it as the old and the new version:

| | Reading the settings of an application of another team that is in a sandbox |
|---|---|
| 13.6 | allowed |
| 14.6.1, 15.6.1, 26.6.2 | macOS asks on the screen whether "viy-guest-daemon" may, and the command waits for the answer |
| 27.3.1 | refused at once, nothing is asked |

So `vm.update` waited for an answer that nobody gave until its time was out. On 27.3.1 it was worse: `defaults export` gives an empty list
there and the code 0, so a test would have said that all settings were kept, without having seen one. Both libraries now press *Allow* in
this one question, which is about the tools of ViyVM itself, and try the folder of the sandbox before they ask for the settings. Where macOS
lets nobody in, the update goes on, and only a test that asks for the data fails; it names the place in System Settings where a person can
let the tools in. macOS wants the password of the user there, and what comes after that was not looked at.

About files on the desktop macOS asks on all five versions, unless the guest tools have made the file themselves. That question is answered
too, and an update with such a file in `keeping:` takes six seconds more.

macOS asks nothing about an application whose certificate is of the same team as that of the guest tools, nor about one without a
certificate. That is why the examples could not show it, and why whoever builds ViyVM themself does not see it with their own applications.

LuLu, which Objective-See signs, was replaced in `/Applications` after it had been opened, on all five versions, and nothing was asked. It
is an application of the menu bar and seldom in front, so the library asks it to quit by a command. When it is in front it gets the keys
that a person uses, and then it asks "Quit LuLu?": the error says now that the application may ask something.

### A window that came in the middle of a test

The example for LuLu failed in one of its tests, three times of three when that test was the first one in a new VM. LuLu looks for an update
of itself half a minute after each start, and on this day there was one: its window came in front of the one that the test worked in. The
preparation of the example switches this off now. After that all of `Examples/LuLu` ran on 27.3.1 in 21 min 24 s: 47 tests passed, 6 showed
faults of LuLu that are known, none failed.

### An application that updates itself

A small application with Sparkle 2.11.0 was made for this, version 1.0 and 2.0, signed ad hoc, and its archives with a key of its own. In a
VM of each macOS it found version 2.0 in the feed that the test library serves there, installed it at a click, and started anew. The test
took 4 to 14 seconds, the runs over all five versions 3 min 17 s in Swift and 3 min 3 s in Python.

[Updates of an application](app-updates.md) has a list of what had not been seen in a VM. Seen now, on all five versions:

- A permission stays for the next version with the same requirement, and is gone with another signature.
- An application in `/Applications` is replaced while it runs, and nothing on the screen asks about it. One that a package has put there
  could not be replaced; see above.
- `systemextensionsctl list` and `codesign` answer to root outside of the session of the user. `NSRunningApplication.terminate` from a
  command asks nobody.
- `defaults export` of an application without settings gives an empty list everywhere. For one in a sandbox see above.
- Apache of macOS serves the feed, and http to `localhost` is allowed.

## Other checks

- Tests in Python that fail on purpose, on 13.6: the report has the message, the line, a picture of the screen, the film, the elements and
  the events of each. The VM of the first one was kept, and `machine.txt` tells how to go on with it. A test process that was killed with
  `kill -9`: its VM was off a second later, and the next tests deleted it. Ctrl-C of `viy test`: its VM was gone within a second, and the
  report says that the run was stopped.
- All values of the conditions, one after another, each read back by a program of macOS: 11 languages, 6 regions, 9 accents, both
  appearances, 4 text sizes, the three switches, 4 amounts of free space and 5 times. Nothing was wrong on all five. macOS 13 has no text
  size for applications, and `viy conditions` says that.
- The main window of ViyVM.app with real VMs: a VM is made, started, stopped and deleted in it, on 13.6, in 30 seconds. What another program
  does with the VM is seen there after 0.3 s. All its windows were drawn in both languages and looked at.
- The [window for the network of a VM](network-window.md) came on the 26th, from a branch of its own. With everything put together its live
  test passed on 14.6.1 and 26.6.2 too, in 43 and 47 seconds, and a request was in its list after 0.2 and 0.8 seconds.
- `viy doctor` while the screen of the Mac was locked. The release configuration of everything builds.
- What agents get to read before their first request: 26 tools with 36,239 characters.
- A click takes 0.17 s, and 0.19 s with the look at what lies there, which the journal and tests made from it need (13.6; the same on 26.6.2
  within 0.01 s).
- The unit tests of `viytest` pass with Python 3.9.6 and 3.13.7; in VMs it ran with 3.9.6.
- No password of the test accounts is in a journal, a file of a run or a log. All three were looked for in 2,023 files, and none was found.

## Not checked

- Updates of 14.6.1, 15.6.1 and 26.6.2, to a release of any version, and to another major version: there the panels up to the first button
  were seen, and nothing was installed. The words of a license and of what macOS asks after such an update are read from macOS 27.4, not
  seen.
- A whole image build with the new end that waits until macOS is at rest.
- Another Mac over a real `ssh`. There was only one Mac, and a stand-in for `ssh`. `VIY_MAC=<name> viy-e2e macs <image over there>` checks
  it. What macOS lets `ssh` read on an external disk was not tried either; the guide says where to allow it.
- What macOS 27 does with the data of other applications after the password was typed in *Files & Folders*.
- Touch ID for rules that allow more. The code is the one that shows a saved password, which was tried before.
- Installing with Homebrew: `brew style` and `brew audit` accept the cask, but the tap does not exist yet.
- `viytest` with pytest 7, which it accepts: it was 8.4.2 each time.
- A CI system that reads the report; `viy test` was only started by hand.
- Any other Mac than this one, and any other macOS on it than 27.4.
