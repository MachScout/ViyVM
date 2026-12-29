# The application

`ViyVM.app` lists the VMs, also those that agents or Terminal started, and creates, starts, stops, copies and deletes them. VMs are
processes of their own: closing the application stops nothing. What can be done with a VM is in the menu *Machine*, in the button
*…* of its row and in its context menu.

![The main window: one VM runs with a slow network, one is saved](../images/machines.png)

It speaks English and Ukrainian: *ViyVM → Settings… → General → Language*. Settings also hold the folders for VMs, the values for new
ones, and the command that connects an agent.

## The window of a VM

*Show* opens the screen of a VM. It only watches until the switch *Control from This Mac* gives control to you. While a person has
control, what agents do in the VM fails with `person_in_control`; they may look and wait for the event `control.released`. Control
goes back with the switch, with Control–Option–Escape, or when the window is hidden. If an agent waits and nobody touches the VM for
two minutes, it goes back by itself after a countdown.

![The window of a VM that an agent works in](../images/vm.webp)

Closing the window or Cmd+Q hides it; the VM goes on. The window also takes screenshots, records a film and types passwords.

## Rules, updates, questions

*Rules for Agents…* in the menu of a machine says [what agents may do](policy.md) in it, and *Settings → Rules* what new machines get. When
an agent needs a yes, a small window asks you, and the question also stands at the bottom of the main window.

*macOS Updates…* installs [a newer macOS](updates.md) in the machine, also a beta. Its state is *Updating macOS…* meanwhile.

## Copies

*Duplicate…* offers the same choices as `viy clone`: the ECID, a full copy of the disk, whether to take the saved state along, and
whether to start the copy.

## Settings of a VM

*Settings…* of a VM that is switched off, or in Terminal:

```bash
viy set demo --cpus 6 --memory 12 --display 1440x900 --retina --sound --share ~/Projects --network control
```

- `--disk 200` makes the disk bigger, never smaller. macOS in the VM takes the new space at its next start; if it can't, the old disk
  comes back by itself. The guest tools have to be up to date first. The file on this Mac holds only what is written, whatever the
  size.
- With `--retina` the screen has twice as many pixels each way. Coordinates and screenshots stay in points; `viy screenshot --full`
  gives all pixels.
- `--share <folder>` shows a folder of this Mac in `/Volumes/My Shared Files`, `--share <folder>:rw` for writing too.
  A folder in which ViyVM keeps its own files, or one that contains such a folder, can only be shared for reading. A VM does not start when
  something has put a link in the place of a shared folder.
- A VM gets only folders that are on one list for all VMs of this Mac. `--share` and *Settings…* put a folder there by themselves, and copies
  of the VM need nothing more. A VM that came from somebody else may name other folders in its settings: then the application asks at the
  start, and `viy start` answers `share_not_allowed`. `viy config shares` shows the list, `viy config shares add <folder>` or `<folder>:rw`
  and `remove <folder>` change it. Folders inside of one on the list are allowed too. `--unshare` takes a folder from one VM, not from the list.
- A folder that a VM needs only once goes to `viy start` and changes no settings: see
  [a folder for one run](command-line.md#a-folder-for-one-run).
- `--network usual`, `control` or `off`; `--new-mac` gives a new MAC address.
- A saved state fits only the settings it was saved with; `--discard-state` gives it up.

A VM whose network mode is *Under control* always starts with [network control](network.md). While it runs, the submenu *Network
Speed* makes its network slow or bad, or takes it away, and *Network…* opens a window with [its connections](network.md#in-the-application),
rules for hosts and DNS, own numbers for the speed, and the recording of packets. A globe next to the state shows that the network is
under control, an orange one that it is not as usual; the window of the VM says so under its name.

## VMs in several folders

```bash
viy config folders add /Volumes/Work/VMs
```

A new VM goes there with `--folder`, and `viy move demo --to <folder>` moves one. To another disk the files are copied and compared
before the old ones are deleted. While a disk is not connected its VMs are listed as `disconnected`.

## Pause and saved state

*Pause* holds a VM where it is, and *Continue* lets it go on: in the menu of its row and in the menu of its window. It keeps its memory
and its place among the two that may run. More in [Command line](command-line.md#pausing).

*Save State and Stop* keeps everything that is open in the VM, and the next start goes on from there. The limits are in
[Command line](command-line.md#saving-instead-of-shutting-down).
