# Registry: results

Date: 2026-12-26. Host: macOS 27.4, M1 Pro, 32 GB. Registry: zot 2.1.24 for macOS on the same Mac, HTTP, no login. The images, the data of
zot and everything that was pulled were on one external SSD (USB, APFS), and other work was running on the Mac. So the times show the order
of things, not the speed of a network. `viy` was a debug build.

Two images of macOS 15.6.1, hardware model v1, with a disk of 128 GB of which about 21 GB are used. The second was made from the first: a
clone was started, 300 MB of random data were written in it, and it was shut down.

## Push

| Pieces | Image | Time | Sent | Pieces sent | Packed size | Most memory |
|---|---|---|---|---|---|---|
| 16 MB | first | 80 s | 19.5 GB | 1349 of 7630 | 20.2 GB | 0.4 GB |
| | second | 37 s | 1.19 GB | 133 | 20.5 GB | 0.4 GB |
| 64 MB | first | 93 s | 19.5 GB | 351 of 1908 | 20.2 GB | 1.4 GB |
| | second | 40 s | 1.75 GB | 55 | 20.5 GB | 1.3 GB |
| 512 MB | first | 172 s | 19.5 GB | 49 of 239 | 20.2 GB | 3.9 GB |
| | second | 57 s | 3.99 GB | 15 | 20.5 GB | 3.4 GB |

- One start of macOS changes more than the 300 MB: blocks all over the disk. With small pieces less is sent for them. 64 MB stays the usual
  size: 16 MB saves 0.56 GB here, for a list of pieces that is four times as long.
- The folder of zot grew by what was sent.
- The packed size counts an equal piece as often as it is in the disk, so it is above what was sent.

**A push that was killed** (`kill -9` after 15 s, pieces of 32 MB): the registry had no image under the tag (404). The second push sent
18.4 GB instead of 19.5 GB; what had arrived was not sent again.

## Pull

Into an empty home, pieces of 64 MB:

| Image | Time | Fetched | Pieces | New on the disk of the Mac | Most memory |
|---|---|---|---|---|---|
| first | 238 s | 19.5 GB | 351 of 1908 | 21.6 GB | 2.0 GB |
| second | 39 s | 1.75 GB | 55 | 0.6 GB | 1.1 GB |

- The disks and `nvram.bin` are equal to those of the originals, byte by byte (`cmp`).
- A VM from the pulled second image was ready after 35 s. The provisioning UDID in macOS is that of the original, and the file of 300 MB has
  the same SHA-256.
- **A pull that was killed** (`kill -9` after 15 s) left no image in the list, only a hidden folder. The next pull fetched 15.3 GB instead of
  19.5 GB, the folder was gone, and the disk is equal to the original.
- **Tart** 2.43.0 pulls the first image from this registry with `tart pull --insecure`, and its disk is equal to the original too. A VM was not started with it.

## Found and fixed

**A push took up to 10 GB of memory.** Foundation hands out objects that live until the autorelease pool is emptied, and the threads that send
pieces emptied it only at their end. So pieces that had been sent stayed in memory. Before the fix, with pieces of 16, 64 and 512 MB: 5.9, 10.1
and 7.8 GB for the first image. Now each piece has a pool of its own; the numbers above are from after the fix. The test
`aPieceLeavesNothingInMemory` fails without it.

**APFS fills small holes.** When it flushes a file, holes under 16 MB between data become zeros on the disk: 15 MB is filled, 16 MB stays, also in
a file of 40 GB. Two tests expected smaller holes to stay and were changed. The code was right: a filled hole is read and recognized by its
SHA-256. Disks with pieces under 16 MB may take a little more place after a pull.

## Not checked

- A registry on another machine, on Linux, over HTTPS, behind a proxy or with a login. The login was tried only against the registry in memory
  of the unit tests.
- Several Macs that push or pull at the same time, and a network that breaks off instead of a program that is killed.
- `--replace` with a real image, and pulling an image that Tart pushed.
- Other systems than macOS 15.6.1, and the new hardware model.
- Cleaning up in zot: deleting tags and what `gc` gives back.

## Joined with the other features

Date: 2026-12-26, the same Mac, a debug build of this branch after the other features were merged into it. Image: macOS 13.6, hardware model v1, a disk
of 128 GB of which 16 GB are used. Two homes of ViyVM on one external SSD stood for two Macs. The registry was a small one written in Python for
this check, on 127.0.0.1, over HTTP and with a login: these numbers tell nothing about zot. Other work was running on the Mac.

| Step | Time | Over the network |
|---|---|---|
| Push | 39 s | 14.9 GB, 297 of 1908 pieces |
| The same image once more | 22 s | nothing |
| Pull, killed after 28 s, and the same pull again | 28 s and 36 s | 9.4 GB and 6.0 GB |
| Push of a newer version: macOS was started once, and 100 MB of random data were written | 24 s | 0.95 GB, 41 pieces |
| `pull --replace` of it on the other "Mac" | 27 s | 0.95 GB, 41 pieces |

- `disk.img` and `nvram.bin` were equal to the originals byte by byte, after the pull that had been killed and after `--replace`.
- Without a login and with a wrong password nothing was sent, and the message names `viy registry login`.
- Without `--replace` the newer version was refused. With it the rules for agents of the old image (`--preset careful`) stayed.
- A VM made from the old image started after that. macOS of the newer image started too, for `viy image ready`, and a copy of it had the rules.
  The file of 100 MB was not looked at from inside of a VM.
- `viy doctor` told of the killed pull and how much room it took, and said nothing of one that was still going on.
- An image of `viy image ready` was refused before the registry was asked anything.

Good to know:

- A `viy` that was killed while it wrote to this disk took up to 25 s to be gone. Until then the same pull says that the image is being pulled
  already.
- Each push gives an image a new digest, also when nothing is different: its description holds the time of the upload. Other Macs then need
  `--replace` for an equal image, and images made with `viy image ready` have to be made anew there.

Still not checked: two real Macs, zot with this version, HTTPS, several Macs at the same time, a network that breaks off, an image pushed by Tart,
macOS 26 and 27 and the new hardware model, cleaning up in a registry.
