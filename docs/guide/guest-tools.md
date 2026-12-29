# Guest tools

They are the part of ViyVM that works inside a VM: `ViyGuestTools.app` in the session of the user, and `viy-guest-daemon`, which
runs as root. They talk to the host over a socket of the VM, not over its network, so everything works offline too.

> **Only for VMs. Never install them on your Mac.** They let the other side run commands as root, copy files and control every window. Their
> installer refuses to work outside a virtual machine. What belongs on your Mac is ViyVM.app with `viy` and the [MCP server](agents.md).

| Without guest tools | With them | With them and Accessibility |
|---|---|---|
| Pictures of the screen, text recognition, mouse and keyboard by coordinates, waiting for a still screen or a text, recording, [accounts](accounts.md) that a person has allowed for it. Also on the login screen | Windows, applications and events, commands, files, pasting, settings for testing, the keyboard layout for typing, names of applications in the network log | Elements of windows: read them, click them by name, wait for them, set their values |

An image from `viy image build` has them already, and `viy image import --install-tools` [installs them](images.md#importing-a-vm) in the VM
of another program. To put them into a VM of your own, start it with their disk:

```bash
viy start <vm> --window --disk /Applications/ViyVM.app/Contents/Resources/ViyGuestTools.img
```

and in Terminal of the VM run:

```bash
sudo "/Volumes/ViyVM Guest Tools/install.sh"
```

In the application the same is *Install Guest Tools…* in the menu of the machine. Then allow *ViyGuestTools* in System Settings →
Privacy & Security → Accessibility, if you need the elements of windows.

Later versions go into a running VM from the host, and the Accessibility permission stays:

```bash
viy tools update <vm>
```

Any program in a VM can say that it is the guest tools. So the host connects to them at a port that macOS gives only to root, and the
daemon gives the application its connection only after macOS has checked its signature. None of this helps against a program that is root in the VM.

When something needs newer guest tools than a VM has, the answer is `tools_outdated`, and everything else goes on working.

Mouse and keyboard need no guest tools: a service of macOS takes them into the VM. Now and then, in about 1 of 60 starts, macOS 13 has no
mouse after that. So whenever the guest tools call in, as after a login, ViyVM moves the mouse by a few points and back and sees whether it
moves. If not, it starts this service anew and writes that into `run.log` of the VM. If that does not help either, the state of the VM says
so.

The daemon installs an update only when it has the signature of the same developer as the guest tools that are there. For guest tools
that you build yourself, see [Development](../development.md#signing).

When an image is built, or imported with `--install-tools`, the guest tools also apply settings for testing: no sleep, no screen saver and no screen lock, login without a
password, GMT as the time zone, seconds in the clock, no analytics, no windows restored after a start, and the usual direction of
scrolling.

Processes that the guest tools start, for example with `viy exec`, do not get the Accessibility permission of the guest tools. With `--root`
they are root, but what macOS lets happen only after a question to a person is refused, such as deleting a user.

## Files that macOS guards

macOS holds the guest tools responsible for every command of `viy exec` and for every copy, also with `--root`. Without Full Disk Access
it guards these from them:

| What | What happens |
|---|---|
| Desktop, Documents, Downloads | macOS asks on the screen of the VM whether *ViyGuestTools* may |
| Data of applications in a sandbox, also their settings with `defaults write` | macOS 14 to 26 ask too. macOS 27 refuses and shows the notification *Data Access Blocked* |
| The database of permissions (`TCC.db`), `systemsetup -setremotelogin` | refused without a question. A script that reads permissions there finds none, although they are given |

A command or copy that waits for such an answer is ended after some seconds, and `viy` tells the question. Answer it on the screen and do it
again: macOS remembers the answer, also *Don't Allow*, and then refuses without a question. A command in the background goes on waiting;
`viy exec <vm> --id <id>` tells the question. The question whether a command may control another application, for example with `osascript`, and
all questions with guest tools of 0.1.0 are told only when the time of the command is over. When it is not known whether a command waits for the
question on the screen, `viy` names the question and says so.

macOS lets nobody delete `~/Documents`, `~/Desktop` and their like. A copy of such a folder comes without this rule, so it can be moved and
deleted; other access rules stay.

One permission covers all of it, for as long as the VM and its clones live, also after an update of the guest tools:

```bash
viy grant <vm> full_disk_access guest-tools
```

A question about files that is still open is answered with *Allow* then. Give it to the VM that an image is made of, and all clones have it.
By hand it is the entry *ViyGuestTools* in *System Settings › Privacy & Security › Full Disk Access*. It also counts for a folder that was
refused before. It is about files only: commands don't get the Accessibility permission of the application, and macOS still asks when a
command wants to control another application. An application that is opened with `open` has its own permissions, so a test of an application
still sees the questions of macOS.

Guest tools of 0.1.0 have to be updated first, with `viy tools update <vm>`: there the daemon is a program of its own for macOS, asks
under the name `viy-guest-daemon`, and nothing that is given to the application counts for it.

## What a test can see of them

The guest tools are part of the system under test, and macOS does not hide them:

- *Background Items Added* or *App Background Activity*, once, when they are installed. macOS shows it for everything that starts by itself, and
  only a management profile (MDM) can prevent it. `viy image build` closes it, and neither clones nor updates of the guest tools show it
  again.
- *ViyGuestTools* in the login items, in the lists of permissions, in `/Applications` and `/usr/local/libexec`, and with `viy-guest-daemon` among
  the processes.
- *Data Access Blocked* on macOS 27, only when a command touches the data of another application without the permission above. The guest
  tools themselves touch none.
