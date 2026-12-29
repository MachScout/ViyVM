# Commands, pasting and files: results

Date: 2026-12-24. Host: macOS 27.4. Guests: 13.6 and 27.3.1 (model v1), both with Accessibility.

The guest tools have changed, so images need new ones (`viy-e2e refresh-tools`). Until then background commands, `root` and pasting answer `tools_outdated`; the rest works with old tools, except what changes inside the guest: `--shell` and the clock.

## What is new

| | MCP | Command line |
|---|---|---|
| Start in the background | `vm_exec` with `background: true` → `c1-k7mq runs in the background.` | `viy exec vm --background --shell '…'` prints `c1-k7mq` |
| State and output so far | `vm_exec` with `id` | `viy exec vm --id c1`; ends with 3 while it runs, then with its exit code |
| End it with everything it started | `id` and `stop: true` | `viy exec vm --id c1 --stop` |
| Wait for its end or for a text | `{"kind":"command","id":"c1","text":"Listening"}` in `vm_input` and `vm_wait_for` | `viy wait vm --command c1 [--text Listening]` |
| As root | `vm_exec` with `root: true` | `viy exec vm --root …` |
| Paste | `{"action":"paste","text":"…"}` | `viy input vm --actions '[…]'` |
| Choose a file | `{"action":"choose_file","path":"/Users/admin/rules.json"}` | the same |

`Element.paste` is new in ViyTest.

### Commands in the background

- 16 run at once, the last 20 that ended are kept, until the daemon in the guest ends (restart of the VM, update of the tools). The last four characters of an id are new then, so an id from before is `command_not_found` and never means another command. Elsewhere here `c1` stands for the whole id. The one that ended first is forgotten first.
- `seconds` counts to the end itself, whenever somebody looks. When something it left behind keeps its output open, it counts as ended half a second later.
- Each of the two outputs keeps 1 MiB: the first half and the last half, with a note between them about what was left out. A text that was asked for is noticed as it comes, also when it later falls into the part that is left out.
- Without `timeout` there is no limit; with it 1 s to a day.
- An unknown id is `command_not_found` at once. A command that ended without the text is `command_ended` at once, with its exit code and the end of its output, also when it stands behind another condition that does not hold yet. With `any` another condition that holds comes first.
- `vm_wait_for` with a command may wait 600 s, everything else 60 s as before. In `vm_input` the limit stays 60 s, because the input of others waits behind it.
- `stop` finds what is below the command and what is still in its process group, so also a child whose parent has ended. Something that makes a session of its own (`setsid`, a job of launchd, an application started by `open`) is not found. The time limit of an ordinary command ends the same things now.
- Only processes that are known to belong to the command are ended, by their number and the time they began. After the command itself has ended, its process group counts only while one of them is still in it. What such a rest has started and left behind since the last look, when it has ended itself, is not found.
- Looking at a command is allowed while a person controls the VM; starting and stopping is not.

### Pasting

The guest puts a promise on the pasteboard, so it sees when the application takes the text, and half a second later gives back everything that was there, formatted text too. When nobody takes it in 5 s, the action fails and says so. A program in the VM that reads the pasteboard by itself, such as a clipboard manager, can't be told from the application, because macOS does not say who reads. If it reads at once, before Cmd+V, the answer says that nobody knows whether the text arrived. If it looks only now and then, it may read just after Cmd+V: then a paste that landed nowhere is told as done, or the old content is back before a slow application has read the new one. The text has the mark by which such programs leave it out (`org.nspasteboard.TransientType`), but not all of them heed it. So where one runs, check the field afterwards. At most 200,000 characters. The keyboard error for a letter that the US keyboard does not have points to it.

If macOS (15.4 and later) would ask before ViyGuestTools may read the pasteboard, it does not read it: the text is pasted, and the answer says that what was there before is gone. In the images with Accessibility this did not happen, also not on 27.3.1.

### Choosing a file

For an open panel on the screen, or one that comes within `ms` (5 s without it). In a save panel it sets the folder and the name, and reads the name back before it saves. The path is confirmed only when the panel proposes that very place: the whole path is compared, with `~` and links resolved in the VM, and a proposal without a path is not taken. It fails, and says why, when there is no panel, when there is nothing at the path (then the field for the path is closed again), when the button is disabled, and when the panel stays open, for example with a question about replacing a file, which is left to the agent. Needs Accessibility. Only panels of macOS itself are known.

The path and the name are set through Accessibility and not typed. In an application without an Edit menu, as most tools of the menu bar are, Cmd+A and Cmd+V do nothing, also in its panels: a second path was written behind the first one, and names with letters that the US keyboard does not have could not be given at all. macOS proposes nothing for a link to a file, so such a link is followed in the VM before the panel gets the path; a link to a folder is left as it is.

### Smaller things

- `--shell`: `log` is `/usr/bin/log`, and a pattern without a match stays as it is. Patterns that match work as before.
- A wait for an element finds what a click by element finds, so the text of a label counts. `gone` stays strict: a window or a menu with the name, or an element that did not tell its place, is not gone. New: an item of a closed menu, which has no size, counts as gone.
- The settings for test machines (`vm.apply_settings`) switch on the seconds of the clock. ControlCenter is started anew only when they were off.

### With a VM that an older viy started

Its runner goes on with the old code. Running as root, starting in the background and looking at a command have methods of their own (`vm.exec_root`, `vm.exec_start`, `vm.exec_look`), so such a runner refuses them instead of running the command as the user or in the foreground. It refuses the condition `command`, `paste` and `choose_file` too, before anything is done. The error says to stop the VM and start it again.

## Measured

| | 13.6 | 27.3.1 |
|---|---|---|
| 42 Ukrainian characters pasted into TextEdit | 0.7 s | 0.7 s |
| 10,120 characters pasted | 0.8–0.9 s | 0.8 s |

By its own pace of about 20 characters a second `type` would need some 8 minutes for the second. Other builds were running meanwhile. The descriptions of the tools grew from 26.9 to 28.8 thousand characters. Whether agents use all this is not measured.

## Checked

| | Result |
|---|---|
| `scripts/test.sh` | After the review: Shared 23, Guest 69, Host 315 passed, in the second run. `answersRequestsWhileOneIsSlow` of `HostLinkTests` failed in the first, and in 3 of 10 runs of the Guest tests in all, on a busy Mac: it expects 16 MB to be encoded in 0.3 s. Neither it nor what it tests was changed here |
| `viy-e2e commands ventura-13.6-tools-ax` | passed |
| `viy-e2e commands macos-27.3.1-v1-tools-ax` | passed, after one failure, see below |
| Both again on 2026-12-25, with all changes since the review | passed: 119 s on 13.6, 143 s on 27.3.1 |

The failure on 27.3.1: the save panel had closed, but the file was not there at once, while the Mac was overloaded and a second VM with 27.3.1 ran. The check now looks for the file for up to 5 s and tells the delay. On a calm Mac it was there at the first look, 0.1 s after the panel, as in an earlier run. Whether the file was only late in the failed run is likely but not proven. `choose_file` ends when the panel has closed; whoever needs the file has to wait for it.

`viy-e2e commands` checks on the VM: the text and the end of a background command, both errors, the end of a whole tree of processes (a child, an orphan, one that ignores SIGTERM) as the user and as root, the time limit; `log show`, an address with `?`; root; the clock with seconds on the screen, that `still` holds beside it and that it makes no events in 5 s; the label of a dialog; Ukrainian text in TextEdit and in Terminal, the pasteboard afterwards, also with formatted text; a paste that nobody takes; an open panel with a Latin and a Cyrillic path, a path that is not there, a save panel. With a name `commands-…` instead of an image it uses that running VM and leaves it.

What an application without an Edit menu gets from its open panel, the same on 13.6 and 27.3.1:

| Given | The application gets |
|---|---|
| a folder, `~/viy-files/in` | the folder |
| a link to it, `~/viy-files/way` | the folder, not the link |
| a link to a file, `~/viy-files/link.txt` | the file, not the link |
| `/tmp/viy-tmp.txt` | `/private/tmp/viy-tmp.txt` |
| a file in `~/viy-files` with a Cyrillic name, a space and an apostrophe in it | the same path |

## Not checked

- What the name field of a save panel shows when macOS hides the extension.
- An agent with a model.
- Images without Accessibility: the pasteboard on 27 there.
- That a person who takes control in the middle of a paste gets the pasteboard back: only by a unit test.
- `choose_file` in System Settings; an existing file in the save panel.

## Text for the README

> **Long commands.** `viy exec vm --background --shell 'make test'` prints an id such as `c1-k7mq` and leaves the command running. `viy wait vm --command c1` waits for its end (give the whole id), with `--text Listening` for a text in its output; `viy exec vm --id c1` shows the output so far, `--stop` ends it with everything it started. `--root` runs a command as root.
>
> **Pasting and files.** In `viy input vm --actions '[…]'`, `{"action":"paste","text":"Grüße"}` enters any text at once and gives the pasteboard back, and `{"action":"choose_file","path":"~/rules.json"}` gives a path to the open or save panel on the screen.
