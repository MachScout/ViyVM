# ViyVM.app, second round: results

Date: 2026-12-24. Design: `docs/design/2026-12-24-app-settings-and-machines.md`, section 11. The live checks ran on copies of 13.6 (22G120) and 27.3.1 (26C91).

| Criterion | State |
|---|---|
| 1. The language changes without a restart | the windows were drawn in both languages, the test of the translations passes; the standard menus of macOS change their language only after ViyVM is started again |
| 2. The menu *Machine* = *···* | one and the same table of actions, a test; in the running application exactly the right actions are available for a VM that is switched off; clicking with a mouse was not checked |
| 3. Accounts: create, change, rename, delete, show after confirmation | yes. The real Keychain and Touch ID were checked together with the owner on a made-up account: `viy credentials show` shows the value after the fingerprint and does not show it after Cancel; in the window *Passwords* showing, refusing, copying with clearing, and changing worked, and `viy` sees the change |
| 4. `viy set`: processors, memory, screen, sound, shared folders | yes, 13.6 and 27.3.1; writing to a read-only folder is refused; the VM has a sound device, but nobody has listened to it |
| 5. Retina: the coordinates are the same | yes: the screenshot is 1440×900, with `--full` 2880×1800; a click by coordinates activates exactly the right element (13.6) |
| 6. Disk | 13.6: 64→100 GB, 27.3.1: 100→150 GB; the check of the volume finds no errors, the recovery partition is in place; a failure in the VM brings the old disk back (a test) |
| 7. Clean macOS from an IPSW | 13.6 (v1) in 5 min 20 s, 27.3.1 (v2) in 6 min 40 s, up to Setup Assistant; an interrupted installation was continued. `--auto` from an `.ipsw` file into a folder outside the home folder of ViyVM: 13.6 with user, guest tools and Accessibility was ready after three continuations, because the Mac could not read text from the screen |
| 8. Folders on other disks | yes: 17 GB to another volume in 113 s, with a saved state; a disconnected folder is shown as `disconnected` |
| 9. v2 for 13.6 | `viy create --model v2` refuses before the installation; in the form it is greyed out |
| 10. Secure input | the password fields in ViyVM are the standard secure ones; the state in the VM does not change |
| 11. Existing tests | the unit tests of all packages pass; `viy-e2e` `input`, `screen`, `elements`, `saved`, `textedit` pass on 13.6 and 27.3.1, some of them at the second attempt (see below); `credentials`, `network`, `window`, `work` and `ViyTest` on VMs were **not repeated** after the changes |

## What we learned

- **Saving while the disk grows.** On 13.6 a state that was saved while `diskutil` was enlarging the partition could not be resumed: the guest tools did not answer. Now `viy save` refuses during that time; the growth takes up to 15 s after the login.
- **The place after saving.** When two VMs are running, macOS takes up to 8 s to free the place of the saved one; `viy` waits up to 20 s.
- **Apple's signing server.** Two installations of 27.3.1 failed with "Failed to copy auth install options in DFU mode". The system log of the second one shows a failed TLS connection (`SSLHandshake failed (-9808)`); a few minutes later it went through. `viy` now tries up to four times and names the reason. Two installations with different ECIDs work at the same time.
- **Text recognition** worked at some times and not at others: its model is prepared by the system's Neural Engine compiler, even when the computing is done on the processor. The preparation takes 28–55 s, sometimes fails by itself, and when five ran at the same time all of them failed; sometimes a model that is ready stops working after a few minutes. `viy` can't get rid of this completely from its side. Now the programs prepare the model one after another, after an error a new program is started, and the automatic setup waits up to three minutes and does not count this time against the VM. A model that is ready reads a screenshot in 0.15 s.
- **The greeting of macOS 13** freezes when nothing is done for two minutes, sometimes in a language that the recognition does not read. The automatic setup now moves the mouse when it has seen no text for 20 s.
- **A locked screen of the Mac.** A saved VM can't be resumed while the screen is locked; after unlocking, `saved` passed on both systems.

## Not checked

The new forms with a mouse, except for the window *Passwords*; starting the recovery system, and FileVault, after the disk was enlarged; a real download of *Latest from Apple* (at present it is the same version as in the catalog, so the file was already there).

The scenario `input` on 13.6 stopped once while scrolling down, in the middle of the list, when the Mac was overloaded. The repeat passed; the cause was not looked into separately. `--auto` for 27 through `viy create` was not run.
