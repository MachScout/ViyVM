# Command line

`viy` does everything that the application and the agents do. `viy --help` lists the commands; each has `--help` and `--json`.

```bash
viy clone sequoia demo
```

```bash
viy start demo --wait
```

```bash
viy exec demo -- /usr/bin/open -a TextEdit
```

```bash
viy wait demo --window TextEdit --still
```

```bash
viy input demo click "File" --scope menu_bar
```

```bash
viy changes demo --wait 3
```

`viy changes` shows what is there now at the first call, and after that only what is different. `viy start --window` shows the screen
at once. `viy stop demo` shuts the VM down, and `viy delete demo` deletes a stopped one for good.

Exit codes: 0 done, 1 error; `wait` ends with 3 when the time ran out, `exec` with the code of the command, or 124 when its time ran
out or macOS asked for a [permission](guest-tools.md#files-that-macos-guards) that nobody gave. `viy test` ends with 1 when tests failed and with 2 when not everything could run, `viy doctor` with 1 when something will not work.

These have a guide of their own:

| Command | What it does |
|---|---|
| `viy doctor` | looks whether [this Mac is ready](getting-started.md#is-this-mac-ready) |
| `viy test` | runs UI tests on [several versions of macOS](test-runs.md) |
| `viy make-test <vm> [file]` | writes a [test from the work of an agent](make-test.md) |
| `viy journal [vm]`, `viy usage` | show [what was done in VMs](journal.md), and [the time and tokens](usage.md) it took |
| `viy policy <vm>`, `viy policy --new-vms` | [rules for agents](policy.md) |
| `viy conditions <vm>` | [language, clock, free space](conditions.md) and other things that an application finds |
| `viy system mark`, `marks`, `changes` | [what changed in the system](system-changes.md) of a VM |
| `viy update status`, `channel`, `install`, `wait` | [updates of macOS](updates.md), also to a beta |
| `viy image ready <image>` | an image whose copies [go on from a saved desktop](saved-start.md) |
| `viy image push`, `viy image pull`, `viy registry login` | images on [a server of your own](registry.md), for several Macs |
| `viy macs`, `--mac <name>` or `VIY_MAC` | [VMs on other Macs](macs.md) of yours |
| `viy debug run`, `viy debug wait` | [a build of Xcode](xcode.md) in a VM, with its output and crash |
| `viy net` | [network control](network.md) |
| `viy ip <vm>` | [the address of the VM](network.md#the-address-of-a-vm) |

## In scripts

For agents the tools of [MCP](agents.md) are better; `viy --help` tells the same to those who use the command line all the same.

- **No `sleep`.** A click by element waits up to 5 seconds until the element is there, enabled, at rest and not covered. For
  everything else there is `viy wait`: it ends with 0 as soon as it is so, and with 3 when the time ran out.
- **No list before a click.** `click`, `double`, `right` and `move` of `viy input`, and `viy act`, take `--role`, `--name`, `--id`,
  `--value`, `--row` and `--scope`, or the `--ref` of a list. Exactly one element has to fit; otherwise nothing is done and the error
  lists the candidates. `viy elements` takes the same options as a filter, so it needs no `grep`; `--limit` then counts those that
  fit.
- **Equal buttons in a table.** `--row "curl"` takes the one in the row that has this text, as a whole or else a part of it; alone it
  is the row itself. Only rows that are in sight are known, so filter or scroll a long table first.
- **Several actions at once.** `viy input <vm> --actions '[…]'` takes the list of [`vm_input`](agents.md#waiting-instead-of-pauses),
  with clicks by element and waits.
- **Any text, any file.** `viy input <vm> paste "Grüße, 世界"` enters what `type` can't, and `viy input <vm> choose-file "~/rules.json"`
  answers an open or save panel.
- **What `type` types.** The keys that give this text on the keyboard layout that is active in the VM, also with Option or an accent key. The
  guest tools tell the layout, and it is asked again before each action, so a switch in between is followed. A character that the layout
  does not have is refused before anything is done. Behind a click, a shortcut or a wait, which may choose another layout, it is refused
  when its turn comes, and the answer tells what was done until then. On the login window, without guest tools or with older ones nobody tells the layout,
  and the keys are those of the US one. With an input method, as for Japanese, the answer says that it may make something else of the text.
  macOS may [correct what is typed](conditions.md#corrections-of-typed-text).
- **Who is logged in.** `viy state` says so when nobody is, as on the login window, and says that it is not known when no guest tools
  answer. In JSON it is `loggedIn`, and missing when unknown.
- **Long commands.** `viy exec <vm> --background --shell 'make test'` prints an id such as `c1-k7mq` and leaves the command running.
  `viy wait <vm> --command c1-k7mq` waits for its end, with `--text Listening` for a text in its output; `viy exec <vm> --id c1-k7mq`
  shows the output so far, and `--stop` ends it with everything it started. `--root` runs a command as root.
- **Errors.** The last line alone says what went wrong and what to do about it, so `| tail -1` loses nothing that matters; lists come
  before it. With `--json` the error is JSON, on standard error too.

```bash
viy input demo click "Save" --role Button
```

```bash
viy input demo click "Delete" --row "curl"
```

```bash
viy act demo --role CheckBox --name "Wrap to page" press
```

```bash
viy elements demo --scope screen --role Button
```

`act` goes through Accessibility and needs no place on the screen: it also presses what is covered, and items of closed menus with
`--scope menu_bar`. `input` uses the mouse, as a person does.

## A folder for one run

```bash
viy start demo --wait --share src:~/Projects/app --share results:/tmp/results:rw
```

The VM finds them in `/Volumes/My Shared Files/src` and `/Volumes/My Shared Files/results`, until it stops. The next start is without them.
Neither the settings of the VM nor the list of `viy config shares` change: you have allowed the folder by naming it. For a folder that a VM
should always have there is [`viy set --share`](app.md#settings-of-a-vm).

- The form is `<name>:<folder>`, for reading only, or `<name>:<folder>:rw` for writing too. The name ends at the first colon, so the folder may
  have colons. Put a `/` after a folder whose own name ends in `:rw`.
- A name that the settings of the VM use already is refused, and so is the same name twice. Upper and lower case count as the same.
- A folder in which ViyVM keeps its own files, or one that contains such a folder, can only be shared for reading.
- A saved VM goes on only with the shared folders it had, so it can't get another one: leave out `--share`, or forget the state with
  `--fresh`. For the same reason a VM can't be saved while it has a folder for one run.
- With `--mac` the folder is one of the other Mac. Give its whole path, or one that begins with `~`.
- Agents have no such parameter in `vm_start`.

## Pausing

```bash
viy pause demo
```

```bash
viy resume demo
```

A paused VM stands still in the memory of this Mac: it uses no processor, and goes on in a second or two with everything as it was. It keeps
its memory and its place among the two VMs that may run at a time; to free both, [save it](#saving-instead-of-shutting-down). In the
application these are *Pause* and *Continue*, for agents the tool `vm_pause`.

- `viy state` and `viy list` say `paused`. State, events, network rules, the log of the network and the last picture can be read meanwhile.
  Commands, input, elements, copies and waits fail at once with `vm_paused`, and so does a wait that was going on.
- Input that came before the pause is done first. A command in the background stands still too and goes on; one that somebody waits for
  answers `vm_paused` at once, and nobody knows then how far it came. What was still waiting for its turn is not done, also not later.
- Network rules that are changed meanwhile hold at once. The DNS answers that macOS remembers are forgotten when the VM goes on.
- `viy resume` puts the clock of the VM right and waits for its network. Connections to servers may have been closed by them meanwhile.
- A film goes on over the pause and shows the still picture.
- `viy stop` lets the VM go on and shuts it down, `viy stop --force` switches it off, and `viy save` saves it.
- A VM can't be paused while macOS in it is being updated, a permission is being changed, or its disk grows.

## macOS Recovery

```bash
viy start demo --recovery --wait
```

The VM starts with the startup options, where *Options* leads to macOS Recovery: Terminal, Disk Utility, Startup Security Utility. It holds
for this start only; the next one is a usual one. Setting `recovery-boot-mode` with `nvram` in the VM is refused by macOS, so this option is
the way. For agents it is `recovery` of `vm_start`.

- Recovery has no guest tools, and macOS allows none there. Screenshots, input by coordinates and `viy wait --text` work; commands, elements,
  copies and pasting don't, and say why.
- `--wait` ends when the screen of Recovery is there, not with the guest tools. The state stays `running`, and `viy state` names Recovery.
- A VM with a saved state is refused, because that state belongs to the disk as it is: shut the VM down first, or give the state up with
  `--fresh`. Recovery itself can't be saved.
- `--disk`, `--net` and `--window` work as usual, `--first-boot-account` does not.

## Shutting down

`viy stop` asks macOS to shut down and waits up to 45 seconds. Without guest tools macOS asks on its screen whether it should, and ViyVM
clicks *Shut Down* there, also in Setup Assistant and in Recovery. It finds the button only when macOS shows it in English.

"Hello" and the page with the languages in Setup Assistant take no such request (seen on macOS 14.6.1). There `viy stop` fails after 45
seconds; use `viy stop --force`, as nothing has been set up that could be lost. A VM that is
shut down by `viy stop` before Setup Assistant is finished still *Needs setup* in the application. Everywhere else `--force` loses unsaved work.

## Saving instead of shutting down

```bash
viy save demo
```

The memory of the VM goes into a file and the VM switches off; `viy start demo` goes on from there in about 10 seconds, with
everything that was open. In the application it is *Save State and Stop*, for agents `save` of `vm_stop`. The VM is ready again only when its
network answers. That takes about ten seconds more when this Mac has given its VMs other addresses meanwhile, for example because a
VM with network control was started or stopped.

- The state is used once: when the VM runs again, the file is gone. To keep a moment, copy the saved VM first, or make an image of it.
- Such a copy goes on from the same moment, keeps the ECID and the network address, and so can't run at the same time as its original
  or another copy of that state. `viy clone --no-state` makes a copy that boots, and `viy start --fresh` forgets the state; beside another
  copy the VM then gets a network address of its own. [More](saved-start.md#for-people-and-agents)
- The file is as large as the memory in use, up to all memory of the VM.
- It works only on the Mac that saved it, and may stop working after an update of macOS; then only `--fresh` is left.
- While the screen of the Mac is locked macOS refuses to resume; the state is kept, so unlock it and start again. For runs with nobody
  at the Mac, shut VMs down instead of saving them.
- On macOS 13.6 the guest tools stayed silent for good after 2 of about 100 resumes: then only `viy stop --force` and a new start help, and
  what was not saved in the VM is lost.

## Recording a test run

```bash
viy record start demo ~/Movies/run.mov
```

```bash
viy record stop demo
```

This Mac records, not the VM, also while the VM's window is hidden. Without a file name the film goes to the folder `recordings` next
to the VMs. An existing file is never replaced; a recording ends by itself after an hour, or after `--max-seconds`. It may be asked for
right after the start of the VM, before there is a picture. The film begins at the event `recording.started`, so events can be found
in it by their time. The window of the VM has a button for it too.

## When the picture stands still

Now and then the picture of the screen stops changing although macOS in the VM goes on, for some seconds or for minutes. It was seen four
times in two days of tests, on macOS 13.6 and 27.3.1, and nobody knows why yet. A screenshot then shows the past.

ViyVM notices it after 5 to 9 seconds and says how old the picture is: in `viy state` and `viy screenshot`, with `--json` as `frozen` in
seconds, in `vm_state` and `vm_screenshot` for agents, and in `state.txt` of a failed test. Windows, elements and events do not come from
the picture, so go by them as long as the guest tools answer. If no new picture comes, stop the VM and start it again.

A screen on which nothing changes is not taken for that. While no new picture comes, the guest tools draw a point that nobody can see, every
5 seconds, and its picture has to arrive. So it takes guest tools of this version and a user who is logged in. On the login window, behind a
locked screen and with the display of the VM off nothing is said, and neither is it while the VM starts or macOS installs an update.

What may tell the cause goes into a folder of its own, `vms/<name>/frozen/<time>` where the VMs are: the last picture, the stacks of the
processes on this Mac that make the pictures, those of the window server in the VM, and what this Mac has logged about them in the last
minute. `run.log` of the VM has a line when the picture stops, with this folder, and another one when a new picture comes. The last 5
folders of a VM are kept. When the VM is deleted they move to `frozen` beside `vms`, where the last 30 stay. Look through such a folder
before you give it to anybody: it shows the screen of the VM and has paths of files on this Mac.
