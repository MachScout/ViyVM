# Images

A VM is a copy of an image, and the image is built here, from macOS as Apple gives it:

```bash
viy image build ventura --ipsw 13.6 --accept-license
```

It installs macOS, goes through the first start, makes a user, puts in the guest tools and the settings for testing, and checks a
clone at the end. Nobody has to do anything; it takes 10 to 20 minutes and one of the two places for running VMs. In the
application: *File → Build macOS Image…*. macOS 13, 14, 15, 26 and 27 are supported; checked with 13.6, 14.6.1, 15.6.1, 26.6.2 and
27.3.1.

- The macOS file (IPSW) comes from Apple's server and is kept in `ipsw/` of the folder with the VMs: 12.9 GB for 13.6, 25.7 GB for
  27.3.1. An interrupted download goes on; the SHA-256 is checked. `--ipsw <file>` takes a file of your own, `--ipsw latest` the
  newest version from Apple.
- `--accept-license` says that you agree to Apple's license for that macOS.
- `--accessibility` lets the guest tools read and press the elements of windows. On macOS 27 that opens the whole system to them, so
  keep it to test machines.
- At the end the builder waits until macOS has done what it does once after the first login: Spotlight reads the disk, and macOS 27 goes
  through all applications for Siri and Shortcuts, which alone takes six to eight minutes. Every copy would do it again otherwise.
- The user gets a random password, kept in the Keychain as the account `macos:<image>`. You can [choose the user](#the-user) yourself.

### Following a build

The command prints at its beginning how to follow it from another terminal:

- `viy image list`, or `viy list` for a VM of `viy create`, shows the step and how much of it is done.
- `tail -f <folder with the VMs>/builds/<name>/build.log` shows everything it has done so far. The log goes away with a finished build.
- `viy show build-<name>` shows its screen. Until it is finished the VM has this name, not its own; it is there from the first start of
  macOS on. With `viy create` without `--auto` there is no such VM. `viy state <name>` and all other commands say so too.

A build that stops, for example at a screen it does not know, keeps its last good stage and its VM `build-<image>`. Look at it with
`viy show build-<image>`, go past the screen by hand, then:

```bash
viy image build ventura --continue
```

`--discard` throws it away.

### The user

`viy image build` and `viy create --auto` take the user, the first that is there, from:

| | |
|---|---|
| `--credentials <account>` | an account of [`viy credentials`](accounts.md) with `login` and `password`, and `fullName` if you like |
| `--account -` | standard input: `{"user": "…", "password": "…", "fullName": "…"}`. It is kept as the account `macos:<name>`, because a build may go on days later, and stays when you give the build up: ViyVM says so, and `viy credentials remove` removes it |
| `--account <file>` | the same from a file. The password lies there in clear text, so close the file to others with `chmod 600`, or you get a warning. ViyVM reads it again at later steps: delete it only after the build |
| none of them | the account `macos:<name>`. When there is none, it is made with a random password |

So no file is needed. In a terminal:

```bash
viy credentials set macos:sequoia --field login --field password
```

```bash
viy image build sequoia --ipsw 15.6.1 --accept-license
```

A password is never a word of the command itself: every program on this Mac could read it there.

| Command | What it does |
|---|---|
| `viy image list` | shows images and builds |
| `viy image make <vm> <image>` | turns a VM of your own into an image |
| `viy image import <folder> <image>` | copies a VM of ViyVM, Tart or VirtualBuddy, without its shared folders |
| `viy image ready <image>` | makes an image whose copies [go on from a saved desktop](saved-start.md) in seconds |
| `viy image push`, `viy image pull` | send an image to a [registry](registry.md) and get it from there |
| `viy image delete <image>` | deletes an image; VMs made from it stay |

A VM can also get a newer macOS later, without a new image: [Updates of macOS](updates.md).

## Importing a VM

```bash
viy image import ~/.tart/vms/work work
```

copies a stopped VM of ViyVM, Tart or VirtualBuddy into the images. The original stays as it is: nothing is written into its folder,
which may also be one that you can only read. A VM that runs or is being changed is refused, whichever program it belongs to; while it is
copied, neither Tart nor macOS starts it. ViyVM knows that from the locks of Tart and of macOS on the files. Where these can't be had, as on
some disks in the network, it refuses too, and you copy the folder to a disk of this Mac first. A VM on a shared disk that runs on another
Mac may go unnoticed. One that is only suspended, with its memory saved, has to be shut down before.

From VirtualBuddy come the CPUs, the memory and the first screen, with its size in points and as Retina from 144 pixels per inch on, much as
macOS itself decides: 2560 × 1664 pixels at 218 become 1280 × 832 points. A Retina screen that would have less than 800 × 600 points, such
as the usual one of VirtualBuddy, becomes an ordinary one with the same pixels, 1920 × 1080. What its file does not tell gets the usual
value. Shared folders and more disks do not come along. ViyVM takes raw disks only: for a disk in the format ASIF, which newer versions of
VirtualBuddy can make, the error says how to convert a copy.

An imported image has the guest tools only if they were in the VM. `viy list` and `viy image list` say `installed` when guest tools have
answered in it or in what it was copied from, otherwise `unknown`. ViyVM can install them:

```bash
viy credentials set macos:work --field login --field password
```

```bash
viy image import ~/.tart/vms/work work --install-tools
```

- It starts a copy, logs in, opens Terminal, runs the installer there, applies the [settings for testing](guest-tools.md), and puts the
  copy in place of the image. That takes several minutes and one of the two places for running VMs. The original is not touched.
- `--accessibility` also gives the guest tools Accessibility, which the elements of windows need. On macOS 27 that opens the whole system
  to them.
- The user has to be an administrator. It comes from the same places as [at a build](#the-user), but ViyVM can't make it up here.
- If macOS asks for the password at the start, ViyVM turns that off, as in its own images: the guest tools need a user who is logged in.
- ViyVM goes by what it reads on the screen. So macOS has to be in English with an American keyboard, the login window has to ask for the
  password alone, without a list of users, FileVault has to be off, and nothing may open by itself over the desktop.
- If it does not work, the image stays without guest tools, and the error lists the steps for doing it by hand. Without
  `--install-tools` they are printed too.

## Hardware model and UDID for signing

An application that is signed for development runs only on devices whose provisioning UDID is in its profile. A VM of the new
hardware model (v2) gets a UDID of its own that nobody knows beforehand. With the old model (v1) the UDID is `0000FE00-<ECID>`, and
ViyVM lets you choose the ECID before macOS is installed:

```bash
viy image build sequoia --ipsw 15.6.1 --model v1 --ecid 0x0123456789ABCDEF --accept-license
```

- Clones keep the ECID, also with macOS 27, so one device in the profile covers all of them. `viy list` shows the UDID.
- The UDID depends on nothing but the ECID: a VM made on another Mac with the same ECID has the same one. `--identity-from <folder
  of a VM>` takes the model and the ECID of a VM of ViyVM, Tart or VirtualBuddy.
- Without `--model` the model is the one that the IPSW asks for. Systems that ask for v1, as 13.6 and 14.6.1 do, do not run on v2.
- VMs with one ECID can run together on the v1 model. Two of them can't install macOS at the same time; the second one is refused.
- macOS then reports one serial number and one Hardware UUID for all of them, so MDM and license services see one Mac.

## A clean macOS without an image

```bash
viy create new --ipsw latest --cpus 6 --memory 12 --accept-license
```

makes one VM with macOS as Apple gives it: `latest`, a known version, or an `.ipsw` file of macOS 13 or later. After the
installation `viy start new --window` opens its window with control on, and you answer the questions of macOS yourself. With `--auto`
ViyVM does that and installs the guest tools, as for an image; only for macOS 13, 14, 15, 26 and 27. [The user](#the-user) and
[following it](#following-a-build) are the same too. `--folder`, `--display`,
`--model`, `--ecid`, `--continue` and `--discard` work here too.
