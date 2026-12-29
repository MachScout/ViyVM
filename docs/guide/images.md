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
- The user gets a random password, kept in the Keychain as the account `macos:<image>`. `--account <file>` takes your own:
  `{"user": "…", "password": "…", "fullName": "…"}`.

A build that stops, for example at a screen it does not know, keeps its last good stage and its VM `build-<image>`. Look at it with
`viy show build-<image>`, go past the screen by hand, then:

```bash
viy image build ventura --continue
```

`--discard` throws it away.

| Command | What it does |
|---|---|
| `viy image list` | shows images and builds |
| `viy image make <vm> <image>` | turns a VM of your own into an image |
| `viy image import <folder> <image>` | copies a VM of ViyVM, Tart or VirtualBuddy, without its shared folders |
| `viy image ready <image>` | makes an image whose copies [go on from a saved desktop](saved-start.md) in seconds |
| `viy image push`, `viy image pull` | send an image to a [registry](registry.md) and get it from there |
| `viy image delete <image>` | deletes an image; VMs made from it stay |

A VM can also get a newer macOS later, without a new image: [Updates of macOS](updates.md).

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
ViyVM does that and installs the guest tools, as for an image; only for macOS 13, 14, 15, 26 and 27. `--folder`, `--display`,
`--model`, `--ecid`, `--continue` and `--discard` work here too.
