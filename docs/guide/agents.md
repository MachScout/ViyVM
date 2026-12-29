# Agents

`viy mcp` serves the tools for agents over MCP, on standard input and output. The server works on your
Mac, which may be your personal one. The [guest tools](guest-tools.md) are something else: they work only inside a VM, and nothing of them
is needed on the Mac.

> **Set [rules](policy.md) first.** Without them an agent has no limits and nobody is asked. Inside a VM it can run any command, also as
> root, and through `vm_copy`, recordings and screenshots it reads and writes files of this Mac with your rights. It can also type every
> account that is saved in ViyVM, so save only those that agents may use. Rules can forbid that or ask you first, but they are no wall for
> an agent that has a shell on this Mac. The same holds for every Mac that is [added](macs.md). Work on security comes before version 1.
>
> A start for new VMs: `viy policy --new-vms --preset careful`

## Connect Claude Code

Run this once, in any folder; the tools are then there in all projects:

```bash
claude mcp add --scope user viy -- /Applications/ViyVM.app/Contents/Helpers/viy mcp
```

```bash
claude mcp get viy
```

It should say `Connected`. Sessions that are already open get the tools when they are started again. Where only one project should
have them, run the first command in its folder without `--scope user`. Then ask, for example: *Clone the image sequoia as demo, start
it, and write a note in TextEdit.*

To disconnect: `claude mcp remove --scope user viy`. Another MCP client starts the same command. For Codex:

```bash
codex mcp add viy -- /Applications/ViyVM.app/Contents/Helpers/viy mcp
```

## Tools

| Tool | What for |
|---|---|
| `vm_list`, `vm_clone`, `vm_start`, `vm_stop`, `vm_delete` | Images and VMs. Images can't be deleted from here |
| `vm_pause` | Holds a VM where it is, and lets it go on: see [Pausing](command-line.md#pausing) |
| `vm_state` | IP address, active and running applications, and a map of the windows that can be seen: frame, layer, visible part. `all` adds covered, minimized and hidden ones |
| `vm_changes` | Only what is different since the last look: windows, focus, elements |
| `vm_screenshot`, `vm_input` | Picture, also into a file on this Mac; mouse and keyboard, clicks by element, pasting, open and save panels, waits between actions. Pictures, coordinates and waits for a still screen work in every VM, also without guest tools and on the login screen |
| `vm_record` | Film of the screen into a file on this Mac |
| `vm_elements`, `vm_element_action` | Elements of the focused window and of menus and dialogs above it, or of another part. Need Accessibility in the VM |
| `vm_wait_for`, `vm_events` | Wait for a window, element, text, application, event, connection, question to DNS, the end or the output of a command in the background, or for the screen to stop changing; see what happened |
| `vm_exec`, `vm_copy` | Commands as the user of the VM or as root, also in the background; files and folders both ways |
| `vm_network`, `vm_network_log`, `vm_network_capture` | Slow, bad or no network, blocked servers, own answers of DNS; connections and questions to DNS with their applications; packets into a `.pcap` file. Only for a VM started with `network: true` |
| `vm_credentials`, `vm_type_credential` | Accounts by name. Values are typed by the host and never shown to the agent |
| `vm_permission` | Gives an application a permission through System Settings, or takes it away: see [Permissions](permissions.md) |
| `vm_conditions` | Language, region, time zone, clock, free space, appearance and text size, and back: see [Conditions](conditions.md) |
| `vm_system_changes` | `mark` before an installation, `changes` after it. For a removal compare with the mark from before the installation: see [What changed in the system](system-changes.md) |
| `vm_update` | A newer macOS in the VM, also a beta: see [Updates of macOS](updates.md) |
| `vm_debug_run`, `vm_debug_wait` | Build a scheme of an Xcode project on this Mac, run it in the VM, tell its output, exit code or crash. You are asked before the first build of a project: see [Builds from Xcode](xcode.md) |
| `vm_make_test` | Writes a test from the work in this VM. Ask for it with the task, so that it is called before `vm_stop`: see [From the work of an agent to a test](make-test.md) |

Each answer about a VM ends with the new events there, up to 20, each told once. With `changes: true`, `vm_input` and
`vm_element_action` also answer with what they changed on the screen.

Applications of the menu bar, without an icon in the Dock, are told and waited for like others, unless they are a part of macOS. A
crash comes as the event `app.crashed` with its cause and the path of the report in the VM, once macOS has written it: that took 14
seconds on 13.6 and 43 on 27.3.1. To notice the end at once, wait for the `app` with `gone`.

When `vm_screenshot` or `vm_state` says that the picture of the screen is old, it does not show the present: macOS in the VM goes on, but no
new picture comes. Then go by windows, elements and events, which do not come from the picture. See
[When the picture stands still](command-line.md#when-the-picture-stands-still).

## Waiting instead of pauses

One `vm_input` can go through several windows without a look in between:

```json
[{"action": "key", "keys": "cmd+s"},
 {"action": "click", "element": {"name": "Save", "role": "Button"}},
 {"action": "wait", "for": {"kind": "window", "title": "report"}},
 {"action": "wait", "for": {"kind": "still"}}]
```

- `click` and `move` take an `element` (`name`, `role`, `id`, `value`, `row`, `scope`, or a `ref`) instead of `x` and `y`. They wait up
  to `ms`, 5 seconds without it, until the element is there, enabled, at rest and not covered, and then use the real mouse. A part of
  a name counts only when the whole one has not come in a second, and never when it turns the meaning around: "Allow" does not click
  "Don’t Allow". If several elements fit, those spelled exactly like the name win;
  if that still leaves several, none is clicked and the answer lists them with their windows. This needs Accessibility in the VM;
  without it the answer says so at once.
- A control without a name is found by the text that belongs to it, which lists show as `label "…"`; a name always wins over a label.
  What lies out of sight in a scroll area is scrolled into view first, and so is an item of an open menu that goes on beyond the edge
  of the screen. After a click on an item of a menu the next action waits until the menu has closed.
- Buttons that are the same in each row of a table or list are told apart by `row`, a text in their row:
  `{"action":"click","element":{"name":"Delete","row":"curl"}}`. It counts as a whole first, then as a part. Only rows that are in
  sight are known.
- Notifications are in the scope `screen`, and a click on one opens what it is about. To close it, first move the pointer there, because
  only then it has its button: `{"action":"move","element":{"name":"Update found","scope":"screen"}}`, then click `Close` in the same scope.
  macOS 13, 15 and 26 do not tell about this button: there take a screenshot and click the cross in the corner by coordinates.
- `type` presses the keys of the keyboard layout that is active in the VM, and macOS may
  [correct what is typed](conditions.md#corrections-of-typed-text): `vm_conditions` with `textCorrections` false stops that.
- `paste` enters a `text` of any language and length at once, through the clipboard of the VM, and gives the clipboard back what it
  held. `choose_file` gives a `path` in the VM to the open or save panel on the screen.
- `wait` takes a condition of `vm_wait_for` as `for`, with `ms` as the limit, 10 seconds without it. When it does not come, the
  actions after it are not done, and the answer tells which one failed and what is on the screen.
- The condition `still` means that the screen has not changed for half a second, or for a whole one if nothing moved at all. It needs
  no Accessibility. The menu bar and things no larger than a word or two, such as a blinking cursor or a counter, don't count. After
  `ms`, 5 seconds without it, the actions go on and the answer says that the screen was still moving. A still screen is not a finished
  one: when a window has to come, wait for the window.
- `wait` with only `ms` pauses.

A VM that was started by an older `viy` learns this when it is started again. Some of it also needs guest tools of the same version:
`viy tools update <vm>`.

## When something is not allowed

| Error | What it means |
|---|---|
| `not_allowed` | A [rule](policy.md) of the person says no |
| `not_approved` | The person was asked and said no, or nobody answered |
| `person_in_control` | See below |
| `vm_paused` | The VM stands still. `vm_pause` with `resume` lets it go on |
| `mac_unavailable` | The [other Mac](macs.md) can't be reached, has another version, or nobody is logged in there |
| `folder_closed` | macOS asks the person at the screen whether the program of the agent may read the disk with the VMs, or it was told no |

An agent then goes on without it and tells the person what it needs. It does not look for another way to do the same.

With `recovery` of `vm_start` a VM starts [macOS Recovery](command-line.md#macos-recovery), where only pictures, input by coordinates and waits
for a text work.

VMs and images on other Macs are called `studio/test-1` in every tool.

## After a run

[`viy journal`](journal.md) shows what the agent did, and [`viy usage`](usage.md) where the time and the tokens went.

## A person takes over

A person can take control of a VM in its window at any time. Then actions of the agent fail with `person_in_control`. It may look and
wait for the event `control.released`; after that it should look at the screen again and go on.
