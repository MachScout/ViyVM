# Rules for agents

You say what an agent may do in a VM, and for some things ViyVM asks you first.

> **This is no wall.** The rules hold for agents that work through `viy mcp`. They keep an agent from doing something by mistake or too
> quickly. They do not hold back a program that runs on this Mac under your name and wants to get around them. An agent that also has a
> shell on this Mac, as most coding agents do, can run `viy`, which has no rules, call itself something else, change the file with the
> rules, answer a question by itself, or read your files without ViyVM. For untrusted work use a Mac or a user account without anything of
> yours.
>
> One thing holds for all of them: an account with `--confirm`. See [accounts](accounts.md#where-an-account-may-go).

```bash
viy policy demo                                                       # show
viy policy demo --preset careful
viy policy demo --commands ask --files ~/Projects --network deny
viy policy --new-vms --preset careful                                 # for all that are made from now on
```

In ViyVM.app: *Rules for Agents…* in the menu of a machine, and *Settings › Rules* for new machines.

## The rules

Each is `allow`, `ask` or `deny`, and is set with an option of its name, such as `--delete ask`. What was never set is allowed, as without
rules; only `builds` is asked then. A change holds at once, also while the VM runs.

| Rule | What it is about |
|---|---|
| `input` | Mouse, keyboard, elements |
| `commands` | Commands as the user of the VM |
| `root` | Commands as root; never freer than `commands` |
| `files` | Files of this Mac: copies to and from the VM, films, pictures and records of packets with a path. With folders: allowed there, the rule is for all others |
| `builds` | Building an [Xcode project](xcode.md), which runs its scripts on this Mac with your rights. `ask` without a rule. Folders of `files` don't count here: who may write into a project could put a script there |
| `accounts` | Typing the values of [accounts](accounts.md). `--accounts deny --accounts mail=ask` gives one account a rule of its own |
| `network` | Starting with [network control](network.md), changing it, recording packets |
| `permissions` | [Permissions](permissions.md) of macOS for applications in the VM. ViyVM types the password of the VM's user for them, so the rule of the account `macos` counts too |
| `system` | Updates, settings and guest tools of the VM, and everything that has no rule of its own. To install an update the rule of the account `macos` counts too |
| `power` | Starting, pausing, stopping, saving |
| `delete` | Deleting the VM, or its saved state with a fresh start |
| `make` | Making VMs. Only with `--new-vms` |

Looking is always allowed: state, pictures, elements, events, the network log.

| Preset | |
|---|---|
| `open` | Everything is allowed, builds are asked. This is how it is without rules |
| `careful` | Asks before `root`, `files`, `builds`, `accounts`, `permissions`, `system` and `delete` |
| `looking` | Nothing but looking |

`viy policy` replaces the whole rule of each kind that you name and leaves the others. When a change allows more, it asks for Touch ID or
your password; making the rules stricter does not.

## Questions

A window comes up above all others, on the VM's window or in the corner of the screen when that one is hidden. It says who wants what, with
the whole command or path. When the text is longer than the window, you can allow it only after you have scrolled to its end. The window
never takes the keyboard. The main window of ViyVM.app shows the question too; the first answer counts.

- **Once**: only this.
- **Until the machine stops**, **always for this machine**: for a file only the same path and the same use, for a project only this one, for an
  account only this one in the same application and, in Safari, on the same site; for everything else the whole kind, for example every
  command. The window says so. `viy policy <vm>` and *Rules for Agents…* show these answers;
  there, or with `--forget-answers`, you take them back. A new rule also ends the answers that were about its kind.
- For an account ViyVM looks at the field first, which gives it the focus. A wrong field or site is refused at once, and you are not
  asked. The question names the field, the application and the site; the name of a field is chosen by the page. After your answer
  all of it is looked at again: when the focus has moved meanwhile, also to another field of the same page, nothing is typed. When the application or the site can't be told, as in another browser or in a VM without
  guest tools, there is only *Once*. Answers for an account from ViyVM 0.1.0 named no place and are asked again.
- **While this agent works**: for starting and stopping, and for making VMs. It ends with the agent, or when you change a rule of this VM.
- **Don't allow**: the agent is told, and exactly the same is not asked again in this run, unless you change the rules.

The agent waits for two minutes; then it is refused with `not_approved` and goes on without it. The same happens when the VM is switched
off meanwhile. A rule that says no answers `not_allowed`. So on a Mac that nobody looks at, `ask` means no.

Starting, deleting and making a VM is asked by ViyVM.app, which opens for it in the background.

## New VMs and copies

A copy gets the rules of what it was made from and those for new VMs, the stricter of both. Your answers do not go with it. An image
carries the rules of the VM it was made from; `viy policy <image>` shows and changes them. An image from a [registry](registry.md) comes
without rules, and one that takes the place of an older one keeps the rules of that one.

Rules of one VM are worth little if the agent can use another one. Set them for new VMs too, or forbid `make`.

VMs on [other Macs](macs.md) have their rules there. Making, starting, stopping and deleting them, and files of this Mac that go to them or
come from them, are judged by the rules for new VMs of this Mac. When these rules can't be read because their disk is away, nothing is allowed.

## What the rules do not reach

- `input` is as much as a person has at that Mac: Terminal can be opened and `sudo` typed with a known password. Who wants to forbid `root`
  has to think of `input`, `commands` and the account `macos` too.
- `files` is about what ViyVM copies and writes. The VM has its own network, and [shared folders](app.md) of this Mac stay open to every
  program in it.
- Without a rule for `files` an agent can write everywhere on this Mac where you can, also into files that your shell runs. Only the files
  of ViyVM itself, the rules among them, no tool can write.
- A path is followed to where it really leads, and looked at again right before the file is opened. A program that swaps a folder for a link
  in the last moment could still win; one in the VM can do that only in a folder that is shared for writing.
- Tests, `viy` and you yourself are not judged. A VM that an older ViyVM has started has no rules until its next start.
- If the file with the rules can't be read, agents may only look. `viy policy <vm> --preset …` writes a new one.

## Afterwards

`viy journal <vm>` shows each decision: what was asked, what you answered, what a rule refused, and the rules themselves whenever they
changed. Decisions before a VM runs, such as making one, are in the journal of the agent:
`viy journal` lists it as `agent mcp-…`, and `viy journal mcp-…` shows it.

The rules are in `policy.json` in the folder of the VM, and those for new VMs next to the folder `vms`.
