# Guest tools: results

Stage 2 of the [plan](../plans/2026-12-23-first-version.md). Date: 2026-12-23. Host: macOS 27.4, M1 Pro. Guests: Ventura 13.6 (model v1) and macOS 27.3.1 (model v2). The table below is for Ventura; what is different on macOS 27 has its own section.

The scenarios `prepare-tools`, `prepare-ax` and `first-boot` named here are gone: `viy image build` does all of that now.

| Check | Result |
|---|---|
| Installing the guest tools from a read-only disk (`viy-e2e prepare-tools`) | works, after a restart both parts come up by themselves |
| From `viy start` to `guest_ready` | 11.6–15.9 s, the limit is 20 s |
| TextEdit window: open, move, resize, close | one event for each action, the frame matches the list of windows |
| Closing a window | `confirmed: true` |
| Locking and unlocking the screen | `session.locked`, `session.unlocked` |
| `ViyGuestTools` killed | it connects again by itself, the events contain `events.gap` |
| `ViyGuestTools` hangs | after 15 s it counts as lost; the VM still shuts down through `viy-guest-daemon`, in 1–1.3 s |
| A command from the daemon in the user's session | `open` works, uid 501, **no** Accessibility, even when `ViyGuestTools.app` has it |
| Accessibility permission for `ViyGuestTools.app` started by launchd | the scenario `viy-e2e prepare-ax` switches it on, and it holds after a restart |
| Settings of the guest (`settings.apply`) | all `ok`, the time zone too |
| The scenarios of [stage 1](runner.md) on the new images: `smoke`, `input` | passed |

Images: `ventura-13.6-tools` (without Accessibility), `ventura-13.6-tools-ax` (with it).

## macOS 27.3.1 (26C91)

The IPSW was downloaded from Apple's servers; its SHA-256 matches the one in the server's answer. The license was accepted with the owner's consent on 2026-12-23.

| Check | Result |
|---|---|
| Installing from the IPSW, model v2 | about 6 min |
| First start with `--first-boot-account` (`viy-e2e first-boot`) | account, automatic login and desktop in 60 s, without Setup Assistant |
| A clone of the installed system with a new ECID | works |
| Guest tools (`prepare-tools`), settings of the guest | work, all `ok` |
| From `viy start` to `guest_ready` | 17–20 s for one VM (the limit is 20 s); 25 s when two are starting |
| `viy-e2e tools`: windows, events, failures of `ViyGuestTools`, shutdown | passed |
| `viy-e2e input` | passed |
| Two v2 VMs with one ECID | the second one is refused |
| Accessibility, full access (`viy-e2e prepare-ax`) | can be switched on, holds after a restart and in a clone with another ECID; the daemon's commands don't have it |

**Accessibility on 27.3.** The section in System Settings is now called "System & App Protection Override". There is no system dialog that asks; an application is added with the "+" button, from a list of those that asked for the permission recently. Then there is a choice: "Override System Protections" (full control of the system and access to all data) or "Choose Apps" (control of the chosen applications only). On 2026-12-23 the owner chose full access for the test VMs. The system asks to confirm five points one by one: all data of applications; hidden and deleted photos; the history and the sites where the user is logged in; control of the Mac, its programs and settings; everything that is typed, and all windows. The scenario confirms exactly five and stops if there are more.

**What this means for credentials.** With this permission ViyGuestTools could technically see typed passwords (on Ventura with Accessibility too). Our code does not do that and does not receive passwords, but images with `-ax` are not for personal data.

Images: `macos-27.3.1-clean` (never started), `-base` (account), `-tools` (guest tools), `-tools-ax` (full access).

## The host's display is asleep

Checked on both systems with the Mac locked: `viy-e2e tools` passed. For macOS 27 the HDR of the virtual display had to be switched off (`enableHDR`, not in the public headers): with HDR the guest draws through a `CAMetalLayer` that can't be read, and ScreenCaptureKit does not work while the display is asleep.

## Findings

- loginwindow keeps a running list of the open applications (`TALAppsToRelaunchAtLogin`) and opens them after the login, whatever its settings say. `viy-guest-daemon` clears the list before a shutdown. After a forced stop the applications may come back.
- A second instance of `ViyGuestTools` knocked the first one off the connection; now it ends at once.
- A new window is still growing when it can already be seen (an animation on 27, TextEdit on 13.6). So `window.opened` is sent when the frame has come to rest, after a second at the latest.
- On the lock screen the password is typed right away; an extra Return before it spoils everything.
- On macOS 27 the keyboard does not work after the login until there has been a click.
- The shutdown dialog on 27 has its buttons in a column.
- Settings of "this host" (`defaults -currentHost`) get lost in v2 clones, because those have another ECID.
- On 27 the saved windows are in a protected folder, so the guest tools switch off the saving itself (`ApplePersistence`).
- The private `_takeScreenshotWithCompletionHandler:` kills the VM's process. Don't use it.

**Not checked:** model v1 with macOS 27.
