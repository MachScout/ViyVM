# Updates of macOS

A newer macOS in a VM that is there already, also a developer beta, without anybody signing in to an Apple Account:

```bash
viy update channel demo beta
```

```bash
viy update install demo --accept-license
```

There is no way back from an update, so do it in a copy, or make one first: `viy stop demo`, `viy clone demo demo-before`,
`viy start demo`.

One whole update was seen so far: from 27.3.1 to a beta of 27.4. In 14.6.1, 15.6.1 and 26.6.2 it was only what System Settings offers, in the
release channel and as a beta. Where a panel is not as expected, nothing is pressed, and the answer tells what is on the screen.

## What it needs

- A running VM with guest tools, and their Accessibility permission.
- The password of the VM's user among the [accounts](accounts.md): `viy credentials set macos:<image> --field password`. It is typed with
  the virtual keyboard into the question of macOS, as for [permissions](permissions.md); it is never given to a command or to the guest tools.
- Free space, in the VM and on the Mac's disk: one and a half times the download and 5 GB. Too little is told before anything begins.
  `viy set demo --disk 120` makes the disk of a stopped VM bigger.
- Your consent to [Apple's license](https://www.apple.com/legal/sla/) for the new version. ViyVM presses *Agree* where macOS asks for it, so
  `--accept-license` is needed each time.

## Channels

```bash
viy update channel demo beta --macos 27
```

- `beta` is the developer beta of the macOS that the VM has; `--macos` takes the one of a newer macOS. Known: 14, 15, 26 and 27.
- `release` takes the VM out of the betas. A beta that is installed stays until a newer release comes.
- The answer tells what Apple offers now. "Apple offers no beta now" is an answer too: right after a release there may be none, and a VM may
  not see the next beta for a while. `viy update status demo` asks again, `--quick` shows only version and channel.
- For a beta that ViyVM does not know yet give both values by hand, `--audience` and `--catalog`. They are in the macOS that belongs to the
  beta, as `DeveloperSeed` in `SeedAudiences.plist` and `SeedCatalogs.plist` of
  `/System/Library/PrivateFrameworks/Seeding.framework/Versions/A/Resources`.

The channel is two settings of macOS (`com.apple.MobileAsset` of root). Betas come from Apple as for any other Mac. macOS clears both settings
itself a minute after an update, so for the next beta begin with `viy update channel demo beta` again. An ordinary restart leaves them.

## Installing

`viy update install` takes the newest offer of the macOS that the VM or its channel has. Another major version has to be named:
`--macos 27`. It then tells how far it is:

| It says | What goes on |
|---|---|
| going through System Settings | the button, the license, the password |
| downloading and preparing | with the percent and the time that macOS shows |
| getting ready to restart | the user is logged out |
| the VM restarts and is silent | one restart or several, 3 to 40 minutes; the time comes from the text on the screen, when there is one |
| the new version runs | its desktop is waited for; if macOS asks for the password there, it is typed |
| installed | the version, and whether the guest tools still have Accessibility |

- **"98 %" for an hour is not a hang.** The update from 27.3.1, 5.1 GB, took 63 minutes on an external SSD: 7 for the download, then 51 in
  which macOS checked its files and System Settings stood at 98 % and "About 5 minutes remaining", then 5 for the restart and the login.
  `viy update wait` writes a line at least every five minutes and says that this is usual. After four hours without a change it gives up.
- The installation goes on when the command is ended; `viy update wait demo` follows it again. `--no-wait` only begins it.
- Meanwhile clicks, keys and changes of others are refused with `update_running`; looking, commands and copies are allowed. From the logout on
  `viy stop` and `viy save` are refused too, because macOS could break. `viy stop --force` always works.
- Each phase is an event, `macos.update`, and `viy state` has a line about it.
- After another major version macOS may show some of its first questions again. This is told, and left to you.
- What else Apple has for the VM, such as Safari, may be installed with it: macOS 14 always, and 15 and 26 in their release channel, have one
  button for both.

## In ViyVM.app and for agents

*macOS Updates…* in the menu of a running machine shows the version, a switch for betas, what Apple offers, and *Install*. The window may be
closed meanwhile.

Agents have `vm_update` with the actions `status`, `channel`, `install` and `wait`. `install` returns at once, and `wait` answers with each new
phase.
