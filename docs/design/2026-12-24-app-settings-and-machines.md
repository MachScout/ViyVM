# ViyVM.app, second round: languages, settings, passwords, configuration, IPSW

Date: 2026-12-24. Status: **approved** on 2026-12-24; the screens were discussed with Codex (GPT-6.3-Astra), and a separate reviewer checked the design against the code. Extends the [design of the app](2026-12-23-app.md) and the [design of the first version](2026-12-23-first-version.md).

Marks: **[decision]** means that the owner said so; **[proposal]** is the author's choice; **[agreed]** means that it was discussed with Codex.

## 1. Why

At present the app can only copy images and start VMs. Everything else is done in the terminal. The owner wants: **[decision]**

1. Settings, and items in the menu bar.
2. To view, add and change passwords. Limits on which VM may use which passwords are not needed: this is controlled from outside.
3. To change the resources and the configuration of a VM.
4. To create a VM not only from an image but also from an IPSW, with its configuration given at once.
5. To choose the language in the settings; Ukrainian and English to begin with.

**Non-goals:** renaming VMs; changing the configuration of an image; an icon next to the clock; extra disks, the clipboard, USB; a bridged network, the microphone, a choice of mouse and keyboard; new MCP tools; translating the `viy` commands, the answers to agents, the errors from `viy` and the messages of `ViyTest`.

**Anti-goals:**
- The value of a password never appears in logs, process arguments, error messages or the pictures made by tests.
- `viy` and the app don't show the value of a password until the person confirms it.
- A failed change of the configuration doesn't damage the VM.
- The app has no VM logic of its own: everything it can do, `viy` can do too.
- ViyVM doesn't change the state of secure input in the VM: it turns it neither on nor off, it only reads it. An option for this is possible some day. The password fields in ViyVM's own windows on the Mac are secure. **[decision]**

## 2. Approaches

**Languages**

| Approach | For | Against |
|---|---|---|
| **A. A function of our own, `tr("…")`, over `en.lproj` and `uk.lproj`; the language comes from the ViyVM settings (chosen)** | Switches at once; works the same in the app (SwiftUI) and in the window of a VM (AppKit, another process) | Every text has to be wrapped in the function |
| B. The language of the process (`AppleLanguages`) | The standard way | Works only after a restart; the windows of VMs would have to be closed |
| C. `.environment(\.locale)` | Little code | Has no effect on AppKit and on strings outside `Text` |

**Access to passwords from the app**

| Approach | For | Against |
|---|---|---|
| **A. The app asks `viy`, and the values go through a pipe between the processes (chosen)** | The Keychain is still read by one program, so there should be no new access prompts; the terminal can do the same | One more command |
| B. The app reads the Keychain itself | Fewer processes | macOS will ask for permission for every item; two programs with access |

**Creating from an IPSW**

| Approach | For | Against |
|---|---|---|
| **A. The same builder as for images, but a VM comes out at the end (chosen)** | The download, going on after a failure and the limit of two VMs already work | The builder has to learn a second kind of result |
| B. Build an image and make a copy of it | Almost no code | An image that nobody needs; going through Setup Assistant by hand is not possible this way |

## 3. Languages

- The choice: "As in the system", Ukrainian, English; each language is listed under its own name. The default is as in the system; if the language of the system is not Ukrainian, it is English.
- The key is the English text. Plurals (Ukrainian has different forms for 1, 2 and 5 machines) go through `.stringsdict`. Dates and sizes follow the chosen language.
- The language is kept in `~/Library/Application Support/ViyVM/settings.json`, where the folder with VMs is already written. The file is written so that the other settings stay. The app switches at once; open windows of VMs get a notification and rebuild the strip, the toolbar and the menus.
- **Limit:** the names of the standard menus of macOS ("Edit", "Window") and the system panels for choosing files take the language of the process. They change the next time ViyVM is opened.
- `viy config language [system|uk|en]`.
- Errors from `viy` stay in English; the title above them is in the chosen language.
- Test: every key exists in both languages, the placeholders (`%@`, `%lld`) match, and no Cyrillic is left in the code of the app and of the window of a VM.

## 4. Menu bar

| Menu | Items |
|---|---|
| ViyVM | About ViyVM · **Settings… ⌘,** · then the standard items |
| File | Create Machine… ⌘N · Build macOS Image… ⇧⌘N · Images… · Close ⌘W |
| **Machine** | Start / Continue ⌘R · Show Screen ⌘O · Hide Screen · Stop… · Save State and Stop · Start Without the Saved State… ‖ Get Info ⌘I · **Settings…** (the configuration of the VM) · Install Guest Tools… · Network ▸ · Event Log ⌘L ‖ Duplicate… ⌘D · Move… · Create Image… ‖ Delete… ⌘⌫ |
| Window | **Passwords ⌥⌘P** · then the standard items |
| Help | Connect Claude Code… |

- "Machine" acts on the selected row of the table. When nothing is selected or the action is not possible now, the item is disabled.
- "Start with Network Control" is no longer in the menu: it is now a network mode in the configuration. `viy start --net` stays.
- The menu "···" in a row and the context menu have the same items from the same code, and act on the row that was clicked, even if another one is selected.
- Deleting and stopping ask in the same way as now.
- The top of the window says "1 of 2 places taken" instead of "1 of 2 running": installing macOS takes a place too. **[agreed]**

## 5. Settings

A window with three tabs. Changes take effect at once, without a "Save" button. Passwords have a window of their own: they are not a setting of the app, but something a person comes back to while working. **[agreed; the first proposal had a tab]**

```
┌ General ─ New Machines ─ Agents ──────────────────┐
│ Language        [As in the system           ▾]    │
│ Main folder     /Volumes/External/ViyVM           │
│                 [Change…] [Show in Finder]        │
│ Other folders   Projects  /Users/…            [-] │
│ for machines    Archive  (Disk not connected) [-] │
│                 [Add a Folder…]                   │
└───────────────────────────────────────────────────┘
```

- **General.** The main folder holds the images, the downloaded IPSW files, the builds and, by default, the VMs. While something in it is running or being built, it can't be changed. **[decision]** Changing it moves nothing.
- **Other folders.** VMs can be kept in other folders too, also on different disks. **[decision]** The details are in section 7a.
- **New Machines.** The default processors, memory, disk and screen size for VMs made from a clean macOS. A VM made from an image takes the values of the image. In the terminal: `viy config new-vm --cpus … --memory … --disk … --display …`.
- **Agents.** The command that connects Claude Code, with a "Copy" button. The present window "Connect Claude Code" goes away: the hint at the bottom and the menu "Help" open this tab.

## 6. Passwords

```
┌ Passwords ────────────────────────────────────────────────┐
│ Users of machines    │ onedrive                   [Edit…] │
│   macos:ventura-13.6 │ login     ••••••     [Show] [Copy] │
│ Accounts             │ password  ••••••••   [Show] [Copy] │
│   onedrive         ◂ │ totp      ••••••     [Show] [Copy] │
│   github             │                                    │
│ [+] [-]              │ Visible fields: Not allowed        │
└───────────────────────────────────────────────────────────┘
```

- The list shows the names of the accounts and the fields. The app does not have the values until the person asks for them.
- **Showing or copying a value** (the icons "Show" and "Copy" beside it) needs Touch ID or the password of the Mac. `viy` itself makes the request, and the request names the account, so `viy credentials show` in the terminal makes it too. What is shown is hidden after 60 seconds, and also when the window loses the focus or another account is selected. **[proposal]**
- What is copied is marked as concealed for clipboard managers, and disappears after 60 seconds if it is still what the clipboard holds.
- `login` and `email` are shown only after the confirmation too: they are in the same item of the Keychain.
- "Edit…" starts editing: fields can be added, replaced and removed, then "Save" or "Cancel". To replace a password, the old one does not have to be shown. Unsaved changes are not dropped without a question.
- **Adding, changing, renaming and deleting** work without Touch ID: this reveals nothing, and scripts with `viy credentials import` work as before. Deleting asks first. Saving writes all changes of an account together.
- After an account `macos:<image>` is renamed, VMs no longer find it; the app warns about this.
- **"Allow in visible fields"** is switched on without Touch ID, and `viy credentials list` shows for which accounts it is on.
- **What this does not protect from.** An agent that controls a VM can type a password into a fake field of its own there, and read it from that field. Only limits on where a password may be typed can prevent this, and the owner decided not to make them. So Touch ID protects from showing a value by accident, not from a malicious agent. For the VMs of agents, use only test accounts.
- Renaming to a name that already exists is refused.
- **A new password and a `totp` key are typed into the standard secure field of macOS.** While the cursor is in it, other programs on the Mac can't read the keyboard. The button "Show" replaces it with an ordinary field for as long as the value is shown. The protection goes off as soon as the cursor leaves the field or the window closes. **[decision]**
- Under "Allow in visible fields" there is an explanation: the password may then be typed where it can be seen on the screen of the VM, so the agent can see it too.
- The field `totp` is called "Setup key of one-time codes" when it is edited and "One-time code" when it is viewed, with the seconds that are left.

Commands: `viy credentials show <account> [--field …]` (asks the person) and `viy credentials edit <account>` (changes as JSON from standard input: `set`, `remove`, `rename`, `allowVisible`). Values never go as arguments.

## 7. Configuration of a VM

```
┌ Settings of “own-ventura” ───────────────────┐
│ HARDWARE                                     │
│ Processors     [ 4 ▾]         of 10          │
│ Memory         [ 8 GB ▾]      of 32 GB       │
│ Disk           16 of 64 GB    [Make Bigger…] │
│ SCREEN AND SOUND                             │
│ Size           [1280 × 800 ▾]  ☐ Retina      │
│ Sound          ☐ Play on this Mac            │
│ NETWORK                                      │
│ Mode           [Usual ▾]                     │
│ MAC address    5a:94:…        [New address]  │
│ SHARED FOLDERS                               │
│ Projects       Only reading              [-] │
│ [Add a Folder…]                              │
│                            [Cancel] [Save]   │
└──────────────────────────────────────────────┘
```

| Setting | Rule |
|---|---|
| Processors | From the minimum of the macOS in the VM to the number of cores of the Mac |
| Memory | From the minimum to the memory of the Mac. Above ¾ there is a warning |
| Disk | Only bigger. A separate action with a confirmation, which says that "Cancel" in the configuration window will no longer undo it |
| Screen | 1280×800, 1440×900, 1920×1080, 2560×1440 or a size of your own. Retina doubles the pixels, and the size in points stays |
| Network | "Usual"; "Under control", which is the same as `viy start --net` but at every start (needs macOS 26 on the Mac); "Off" |
| MAC address | A new random one: the VM will get another IP address |
| Sound | Only playback, off by default |
| Shared folders | In the VM each one is `/Volumes/My Shared Files/<name>`. Only reading by default; writing is switched on for each folder separately, with a warning that programs in the VM will change files on the Mac |

- **When the configuration can be changed.** Only when the VM is switched off. For a VM that is running, the window shows the values and says at the top: "To change the settings, switch the machine off." There is then only one button, "Done".
- **The saved state** fits only the old configuration. The window says so at the top. Changes are possible, but the button is called "Discard the State and Save…" and asks once more; until then the state is intact.
- **Retina and the agent.** Coordinates and screenshots stay in points: one pixel of a screenshot is one coordinate, as now. A separate option of the screenshot gives the full size.
- **A folder is missing** (its disk is disconnected): the VM does not start, and the message names the folder.
- **Copies.** A duplicate takes everything. An image takes everything except the shared folders: they belong to one Mac. If a copy or an image gets a different configuration because of this, the saved state does not go there; the app says so before anything is created.
- **Limits.** At present, values that are too large are silently made smaller. `viy set` refuses instead and names the limit. It locks the VM during the change, so that nobody starts it in the middle.
- `viy set <vm>` shows the configuration, and with options changes it: `--cpus 6 --memory 12 --display 1440x900 --retina --network usual|control|off --new-mac --sound --share <folder>[:rw] --unshare <name> --disk 100 --discard-state`.

### The disk and the space on the Mac

The size of a disk is an upper limit, not the space it takes. The file of the disk is sparse: the Mac gives space only for what is written. It already works like this now; measured on 2026-12-24:

| | Size of the disk | Taken on the Mac |
|---|---|---|
| Ventura 13.6 | 64 GB | 16 GB |
| macOS 27.3.1 | 100 GB | 26–31 GB |
| 13.6: 3 GB written, then deleted | 64 GB | 16.5 → 19.6 → 16.5 GB |
| 27.3.1: the same | 150 GB | 31.5 → 34.9 → 31.8 GB |

From this follows: **[proposal]**

- The default disk of a new VM is 128 GB instead of 64. This costs no space, and the disk will have to be made bigger less often.
- The app shows both numbers everywhere: "Takes 16 GB, can grow to 128 GB". Copies on one disk share the data they have in common, so the sum over the VMs is larger than what is really taken.
- The space is not reserved. If the disk of the Mac fills up, the VM gets a write error. When less than 20 GB is free, the app warns before the start and in the row of the VM.
- The disk has to be APFS: other formats can't do sparse files and instant copies. On another disk `viy` refuses and explains why.

### Making the disk bigger

In macOS the recovery partition lies after the main partition, so a longer file alone is not enough. The order:

1. An instant copy of the disk; from here on, only the copy is changed.
2. The file gets longer, the recovery partition moves to the end, and the partition table is written anew.
3. The copy becomes the disk of the VM, and the old disk stays beside it. There is no saved state any more at this point: it fits only the old disk.
4. At the next start the guest tools enlarge the main partition. The old disk is deleted when the VM reports the new size; if it did not work, `viy` puts the old disk back.

This needs the guest tools of this version; without them `viy set --disk` refuses and says what to update.

**How VirtualBuddy does it.** Steps 1–3 are the same. It leaves step 4 to the person: `diskutil apfs resizeContainer disk0s2 0` in the VM. Its code for enlarging has no limits by the version of macOS or by the model v1/v2, only by the format of the file: raw and sparse can be enlarged, dmg and asif can't. Ours is raw.

**Trial on 2026-12-24** with temporary copies:

| VM | Before → after | Result |
|---|---|---|
| 13.6, v1 | 64 → 100 GB | The partition grew; works after a restart |
| 27.3.1, v1 | 100 → 150 GB | The same |
| 27.3.1, v2 | 64 → 128 GB | The partition grew; a restart was not checked |

- The command with `0` ("all the space") fails here with error -69519 on both v1 VMs; it was not tried on v2. With an explicit size, a little smaller than the partition, it works. So the guest tools give the size explicitly.
- Not checked: starting in recovery mode, a VM with FileVault, a check of APFS itself (`verifyDisk` confirmed only the partition table).

## 7a. Where VMs are kept

- Folders for VMs: the main one and the added ones. An added one has to be on an APFS disk.
- The folder is chosen when a VM is created, copied or duplicated; by default it is the main one. The field is visible only when there is more than one folder.
- **Move…** is for a VM that is switched off; the saved state moves with it. On the same disk this is instant. To another disk the files are copied (only the space that is taken) and checked, and only then are the old ones deleted. **[proposal]**
- On one disk a copy is instant. Between disks it is a full one: the app shows the amount and the progress.
- The name of a VM is unique across all folders: the `viy` commands and the agents refer to VMs only by name. If an added folder has a VM whose name is already taken, it is shown in the list with an explanation, but it can't be started until the name is free.
- When a disk is disconnected, its VMs stay in the list, grayed out, with "Disk not connected". For this `viy` remembers their names.
- The button "-" only takes the folder off the list; the files stay. While something in it is running, it can't be taken off.
- The sockets and the state of running VMs stay in the main folder. The limit of two VMs counts for all folders together.
- Commands: `viy config folders [add <folder> | remove <folder>]`, `viy move <vm> --to <folder>`, the option `--folder <folder>` of `create` and `clone`. The list is in `settings.json`. When `VIY_HOME` is set, the list is not used, so that tests don't see the owner's VMs; `VIY_FOLDERS` takes its place.

## 8. Creating a VM

```
┌ New machine ──────────────────────────────────────────────┐
│ From         [ An image | Clean macOS ]                   │
│ macOS        [Latest from Apple ▾] [Choose .ipsw File…]   │
│              25.7 GB will be downloaded from Apple        │
│ Name         [macos-27        ]                           │
│ First setup, after the installation                       │
│   (•) I will do it myself                                 │
│   ( ) Automatic                                           │
│ ▸ Hardware        4 processors · 8 GB · 128 GB            │
│ ▾ More                                                    │
│   Hardware model  [Automatic (v2) ▾]                      │
│                     v1 · v2                               │
│   ECID            [New ▾]                                 │
│   Folder          [Main folder ▾]                         │
│ ☐ I have read and agree to Apple's license for this macOS │
│                                      [Cancel] [Create]    │
└───────────────────────────────────────────────────────────┘
```

- **From an image:** everything that is there now, plus the processors, the memory and the screen. At first they have the values of the image.
- **Clean macOS:** the known versions (now 13.6 and 27.3.1), "Latest from Apple" (we ask Apple for the version and the address only when this is chosen) or an `.ipsw` file of your own. The size of the download is visible before the button is pressed.
- This is one form, without steps. "Hardware" and "More" are collapsed: the defaults are enough most of the time.
- **Hardware model.** "Automatic", "v1" or "v2"; automatic by default. **[decision]**
  - Automatic is the one that the IPSW itself asks for: for 13.6 it is v1, for 27.3.1 it is v2 (checked with both files).
  - For an old system v2 is visible but grayed out, with an explanation: "This version of macOS needs v1." `viy` learns from the IPSW which models are possible, not from a table of versions. For the known versions this is written in the catalog, for "Latest from Apple" it comes together with the address, and for a file of your own it is read from the file.
  - v1 is always available when the Mac supports it. macOS 27.3.1 has already been installed on v1 and checked.
  - An ECID can be given only for v1: the UDID is then known beforehand, and the form shows it. For v2 this field is disabled, and the UDID can be seen only in the VM itself.
  - A VM made from an image takes the model of the image, and it can't be changed: the installed system is tied to it.
  - The window "Get Info" shows the model that was chosen for a VM as "v1" or "v2".
- **I will do it myself:** after the installation the VM stays switched off, and the table says "Needs setup". Its main button "Start Setup" opens the window with control turned on, and the person goes through Setup Assistant. After that comes "Install Guest Tools…" in the menu of the row. **[agreed]** This works for any version from 13 on that this Mac supports.
- **Automatic:** ViyVM makes a user, installs the guest tools and, if wanted, allows Accessibility, as in the image builder. Only for macOS 13 and 27; for others the choice is disabled, with an explanation. It needs the text recognition of the Mac: `viy` checks it **before** the download and says at once if it does not work.
- While macOS is being installed, the VM is already in the table: "Installing macOS, 42%", with the button "Stop". After a failure there are "Continue" and "Discard…". The app can be closed.
- An installation takes one of the two places for running VMs.
- The name has to be free among the VMs and the builds, and it is taken from the beginning of the installation.
- The automatic setup runs on a screen of 1280×800, and the chosen size is set at the end: some of the steps have fixed coordinates.
- For "Latest from Apple" no checksum is known beforehand. The address and the build number that Apple gave are written down at the beginning, so that a continued build downloads the same file; the size is compared, and the signature of the system is checked by Apple's installer itself.
- An account in the Keychain is created only for the automatic setup.
- `viy create <name> --ipsw <version|latest|file> [--cpus …] [--memory …] [--disk …] [--display …] [--model auto|v1|v2] [--ecid …] [--folder …] [--auto [--accessibility]] --accept-license`, and also `--continue` and `--discard`.
- "Build macOS Image…" stays and has the same form, with the same choice of the model.

## 9. What is kept where

- The processors, the memory, the screen and the MAC address are in `config.json`, as now. The rest (Retina, the mode of the network, sound, shared folders) is in `viy.json`, under a new key: `network` there already means the rules of a saved VM. The new fields are optional, so old VMs and builds that have already begun work as before.
- The file is written as a whole, and only when Virtualization accepts the configuration with the new values.

## 10. Order of work

1. Languages: the function, both translations, the windows of VMs.
2. The settings and the menus.
3. Passwords: first `viy`, then the window.
4. Folders for VMs: the list, the choice, moving.
5. Configuration: `viy set` and the window; then sound, folders, network; separately Retina and the disk.
6. Creating from an IPSW, with the choice of the model.

After each step there is a commit and a built app that can be used.

## 11. Readiness criteria

1. Switching the language changes the main window, the settings and an open window of a VM without a restart; the test of the translations passes.
2. Every action of "···" is in the menu "Machine" and does the same.
3. An account can be created, changed, renamed and deleted from the app. The values can't be seen without a confirmation, and `viy credentials show` from the terminal asks for it too.
4. On 13.6 and 27.3.1, after `viy set` the VM sees the new processors, memory and screen size, has sound, reads a shared folder and can't write to a read-only one.
5. With Retina a click of the agent hits the same element as without it.
6. Disk: on both systems `diskutil` in the VM shows the new size, the VM restarts, the recovery partition stays. A failure at any step, also in the VM itself, leaves the old disk in place or brings it back.
7. From the bundle, without the terminal: a clean macOS from an IPSW is installed, starts and shows Setup Assistant. An interrupted installation goes on.
8. A VM in an added folder starts, is copied between disks and moves; after its disk is disconnected it is grayed out, and after the disk is connected it works again.
9. For the IPSW of 13.6, v2 is grayed out, and `viy create --model v2` with it refuses before the installation. 27.3.1 can be installed both on v1 and on v2.
10. A password field in ViyVM turns secure input on only while the cursor is in it. Typing a password into a VM does not turn it on.
11. The existing live scenarios and tests still pass.

Live checks run only on copies named `test-…` and with a test store of passwords.

## 12. Not checked

| What | If it does not work |
|---|---|
| Touch ID from the process `viy`, started by the app or by the terminal | The app itself asks; there will be no `show` in the terminal |
| The real Keychain through the app: one check by hand, with the owner's consent | Leave editing in the terminal until this is fixed |
| Making the disk bigger: recovery, FileVault, a check of APFS (the rest works in the trial) | Warn, or refuse in this case |
| The network mode "Off" by means of a disconnected device | Remove the device altogether |
| Retina: screenshots, recording, coordinates | Postpone Retina |
| Whether the state of a VM with sound and shared folders can be saved | For such VMs "Save State and Stop" is disabled, with an explanation |
| A shared folder on the desktop or on an external disk: macOS may ask for permission on the Mac | Warn in the window |
| The automatic setup on this Mac: on 2026-12-24 the accurate text recognition fails with an error, and the fast one mixes up letters | Check on another Mac, or when it works again |
