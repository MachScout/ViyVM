# Guest tools

They are the part of ViyVM that works inside a VM: `ViyGuestTools.app` in the session of the user, and `viy-guest-daemon`, which
runs as root. They talk to the host over a socket of the VM, not over its network, so everything works offline too.

| Without guest tools | With them | With them and Accessibility |
|---|---|---|
| Pictures of the screen, text recognition, mouse and keyboard by coordinates, waiting for a still screen or a text, recording, [accounts](accounts.md) that a person has allowed for it. Also on the login screen | Windows, applications and events, commands, files, pasting, settings for testing, names of applications in the network log | Elements of windows: read them, click them by name, wait for them, set their values |

An image from `viy image build` has them already. To put them into a VM of your own, start it with their disk:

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

When an image is built, the guest tools also apply settings for testing: no sleep, no screen saver and no screen lock, login without a
password, GMT as the time zone, seconds in the clock, no analytics, no windows restored after a start, and the usual direction of
scrolling.

Processes that the guest tools start, for example with `viy exec`, do not get the Accessibility permission of the guest tools. With `--root`
they are root, but what macOS lets happen only after a question to a person is refused, such as deleting a user.

macOS guards Desktop, Documents, Downloads and the data of applications in a sandbox. At the first use it asks on the screen of the VM
whether `viy-guest-daemon` may, and the command or copy waits for the answer. macOS 27 refuses the data of other applications without
asking; a person changes that in *System Settings › Privacy & Security › Files & Folders*. macOS 13 does not guard them.
