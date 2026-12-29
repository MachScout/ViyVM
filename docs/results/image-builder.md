# Image builder: results

Stage 6 of the [plan](../plans/2026-12-23-first-version.md). Date: 2026-12-23. Host: macOS 27.4, M1 Pro. The images were built from Apple's IPSW files that were already on the disk.

`viy image build <name> --ipsw 13.6 --accept-license` and *Build macOS Image…* in ViyVM.app do the same thing: installation, first start, user, guest tools, settings, Accessibility if wanted, a check of a clone.

## The images that were built

| Image | Model, ECID | Accessibility | User | Intervention |
|---|---|---|---|---|
| `ventura-13.6-built-ax` | v1, `--ecid` | yes | from a file | the code was fixed during the build, then `--continue` |
| `macos-27.3.1-v2-tools-ax` | v2, new | yes | from a file | none, 13 min |
| `macos-27.3.1-v1-built` | v1, `--ecid` | no | generated | `--continue` after a failed installation |
| `ventura-13.6-built` | v1, `--identity-from` | no | generated | continued several times: the failures below were fixed on this one |
| `test-full-13` (deleted after the check) | v1, new | yes | generated | **none, 9 min 27 s**, with the final code |

The `Provisioning UDID` in the v1 guests is `0000FE00-0123456789ABCDEF`, as expected; v2 has its own.

## Checks on the built images

| `viy-e2e` | 13.6 with AX | 13.6 without AX | 27.3.1 v2 with AX | 27.3.1 v1 without AX |
|---|---|---|---|---|
| `textedit`, 20 rounds in a row | 20 of 20 | 20 of 20 | 20 of 20 | 20 of 20 |
| `input` | yes | yes | yes | yes |
| `tools` | — | yes, ready in 15.3 s | yes, 32.1 s | yes, 29.4 s |
| `saved` (with the Mac's screen unlocked) | — | yes, resumed in 4.1 s | yes, 5.4 s | yes, 5.5 s |
| `elements`, `credentials`, `work` | yes | — | yes | — |
| `smoke`, `window` | — | — | — | yes |

| Other checks | Result |
|---|---|
| Two v2 VMs with one ECID | the second one is refused, `identity_in_use` |
| Both places taken | `vm_limit` before the installation begins |
| Interrupted during the installation, then `--continue` | yes |
| `--discard` after an interruption | the folder and the user are deleted; the VM too |
| ViyVM.app: start, stop and discard a build | yes, the live test `aBuildIsStartedStoppedAndGivenUp` |
| Saving while the screen is being recorded | the film is finished and plays, the VM went on |

27 still takes more than 20 s to be ready, as in [stage 5](mcp-and-files.md).

## Findings

- **After Setup Assistant, Ventura asks for the password at every start.** The builder logs in by itself and switches automatic login on.
- **Two installations with one ECID at the same time disturb each other.** Three times the installation failed with "failed to start" or "failed to start in time", while a build with another ECID next to it passed. When the second VM with the same ECID was already running and not being installed, there was no failure. Such an attempt now gives `identity_in_use`. The cause is inferred from the comparison; Apple does not describe it.
- The installation checks that a place is free before it begins (`vm_limit`), and the error shows the underlying reason from macOS.
- After a new build of `viy-ocr`, the first text recognition prepares the model for about three minutes. The builder starts this during the installation.
- A second click on the same screen comes after 8 s at the earliest: a slow VM may not have drawn the next screen yet.
- The login window of Ventura loses the first letters. The builder now clicks the field, checks the login, and tries up to three times.
- A process started from a worker thread inherited a blocked SIGTERM, so a build could not be stopped from ViyVM.app. This is fixed for builds and for VMs.
- Two builds that were started at the same moment erased each other's user in the **test** file of the credential store. In the Keychain the items are separate. The file now has a lock, and the builder checks the user before the long stages.
- A build does not depend on the window of ViyVM.app: it is a separate process.

## Limits

- Only 13.x and 27.x are supported. For other versions there is no Setup Assistant recipe. (Since then 14, 15 and 26 came too: [images](images.md).)
- Downloading from Apple's servers was checked only by tests with a stand-in server: the files were already on the disk.
- The builder has not used the real Keychain yet: the checks used a test store.
