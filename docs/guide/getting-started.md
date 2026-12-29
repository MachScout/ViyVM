# Getting started

## What you need

- A Mac with Apple silicon and macOS 15 or later. Network control needs macOS 26 or later. So far ViyVM was tested only on macOS 27.4
  with an M1 Pro.
- Free disk space: about 70 GB for the first image. The macOS file from Apple takes 13 to 26 GB, building asks for 40 GB more, and the
  image takes 15 to 30 GB in the end. VMs made from an image share its blocks, so each takes only what it changes. The disk has to be
  APFS for that; an external one is fine.
- macOS allows two running macOS VMs at a time on one Mac.

## Install

Download `ViyVM-<version>.zip` from [Releases](https://github.com/MachScout/ViyVM/releases), unpack it and move
`ViyVM.app` to `/Applications`. Everything is inside the application, also the `viy` command. To call it by name in Terminal:

```bash
sudo mkdir -p /usr/local/bin && sudo ln -sf /Applications/ViyVM.app/Contents/Helpers/viy /usr/local/bin/viy
```

To build it yourself instead, see [Development](../development.md).

### Is this Mac ready?

```bash
viy doctor
```

looks at what usually gets in the way, and says what to do about it: the Mac and its macOS, the folder with the VMs and the free space,
the application, places for running VMs, what interrupted builds and runs have left, images with old guest tools or without
Accessibility, missing accounts, sleep and lock of the screen, Swift for UI tests, and whether Claude Code and Codex start a `viy` that
is there. It takes a few seconds and changes nothing.

- `ok` is fine. `advice` works, but may get in the way. `PROBLEM` will not work until it is changed. `not known` could not be read.
- It ends with 1 when there is a problem, otherwise with 0. `--json` prints `ready` and `findings`, each with `name`, `state` (`fine`,
  `advice`, `problem`, `unknown`), `text` and `advice`.
- Of the accounts it reads only the names, and of the files of Claude Code and Codex only how they start `viy`.

### Where the VMs are

Images, VMs and downloaded macOS files are kept in `~/Library/Application Support/ViyVM`. To keep them on another disk:

```bash
viy config home /Volumes/External/ViyVM
```

macOS guards external disks: it asks once for each application that starts `viy`, such as Terminal, an agent or a CI agent, whether it may read
the disk. Until somebody answers at the screen nothing can go on; `viy` then says that it waits for that.

When the disk loses its connection, even for a second, macOS closes all files on it for good. A VM that runs from it is then switched off, and
what was not on its disk yet is lost. `viy list` shows it as failed; start it again when the disk is back.

## The first image

A VM is a copy of an image. The image is made on your Mac from macOS as Apple gives it:

```bash
viy image build sequoia --ipsw 15.6.1 --accessibility --accept-license
```

It downloads macOS, installs it, goes through the first start, makes a user, installs the guest tools, and checks a clone. Nobody
has to do anything; without the download it takes 10 to 20 minutes. In the application the same is *File → Build macOS Image…*.
`--accept-license` says that you agree to Apple's license for that macOS. More: [Images](images.md).

## The first VM

```bash
viy clone sequoia demo
```

```bash
viy start demo --wait --window
```

`--window` shows the screen of the VM. It only watches until you turn on the switch *Control from This Mac* in the window.

```bash
viy exec demo -- /usr/bin/open -a TextEdit
```

```bash
viy screenshot demo demo.png
```

```bash
viy stop demo
```

## What next

- Give the VMs to an agent: [Agents](agents.md).
- Write tests that run without AI: [UI tests](ui-tests.md).
- Everything from Terminal and scripts: [Command line](command-line.md).

## Remove it

Stop and delete the VMs, then delete `ViyVM.app`, the folder with images and VMs, `~/Library/Application Support/ViyVM`, and the
link `/usr/local/bin/viy`. The accounts are in the Keychain: remove them before that in *Window → Passwords* or with
`viy credentials remove`.
