# Images of macOS 14, 15 and 26: results

Date: 2026-12-25. Host: macOS 27.4, M1 Pro. The images were built with `viy image build` from Apple's installers.

## Installers

| macOS | Build | Hardware model the IPSW asks for | Size, bytes | SHA-256 |
|---|---|---|---|---|
| 14.6.1 | 23G93 | v1 | 14,790,601,661 | `e387251e…97b8`, matches |
| 15.6.1 | 24G90 | v2 | 16,814,137,790 | `3d87686b…ea78`, matches |
| 26.6.2 | 25G83 | v2 | 19,772,231,540 | `885503b7…1c95`, matches |

They are in `ipsw/<version>-<build>/` in the folder with the VMs. All three images were made on the old hardware model v1 with the shared test ECID, so their `Provisioning UDID` is the same as in 13.6 and 27.3.1: `0000FE00-0123456789ABCDEF`.

## macOS 14.6.1

Image `macos-14.6.1-v1-tools-ax`, VM `macos-14`. The user is the test user (`images/test-credentials.json`), Accessibility is on.

Setup Assistant (recipe `setup-14.json`) shows the same screens as on 13.6, in the same order: greeting, language, country, languages and keyboard, Accessibility, Data & Privacy, data migration, Apple ID, license, user, Location Services, time zone, analytics, Screen Time, look. There was no Siri screen.

What turned out to be different and was fixed in the code of the image builder:

- **White menu names on a light menu bar.** After a login macOS 14 often writes the names of the menus in white on an almost white bar: in a screenshot the text has level 254 and the background 237–244 of 255. Text recognition reads only scraps there ("inder", "Windo!", "Gol") or nothing, so the image builder did not recognize the desktop. The guest tools can't help with this, because they are not there yet after the first login. Now, when the name of the application can't be seen on the screen, the left part of the menu bar is read once more with its contrast stretched; the darkest 2% of the points don't count, because the pointer may be among them. Checked on 12 screenshots of the desktop from 13.6, 14.6.1, 26.6.2 and 27.3.1: the name of the application is read on all of them. Without the stretching it was missing on three of the four screenshots with a white menu.
- **Analytics stayed on.** Text recognition read the check mark as a letter ("V Share Mac Analytics with Apple"), so the image builder looked for the checkbox to the left of it and considered it unchecked. Now the checkbox is also looked for at the beginning of the text, and after the guest tools are installed the image builder looks at the setting itself (`AutoSubmit`, `ThirdPartyDataSubmit`) and turns it off if it is still on.
- **The notification "Background Items Added"** did not close at the first click, because it was still sliding in. Now the click is repeated until the notification is gone.

Checked in a VM (2026-12-25):

- The image was built from the installer in one go and without intervention in 12 min 45 s. The menu was white on light six times, and the name of the application was read each time.
- A fresh clone: `viy start --wait` took 30 s to `guest_ready`, the UDID is the same, `viy elements` answers, `AutoSubmit = 0`.
- `viy-e2e`: `textedit`, `commands`, `sight`, `window`, `elements` and `permissions` passed; `elements` and `window` on the final image, the others on its previous build.
- Safari 17 adds to the name of a field what stands in it: `Mail start`, and dots for a password. The password itself is not in the elements, but the dots showed its length, and the reference to the field became invalid after the very first letter: because of this `viy-e2e credentials` could not type a password by reference. Pop-up lists (`Size Small`) and sliders (`Volume 50`) changed their names in the same way when they stood inside their `<label>`. Now the guest tools take the content out of the name, and the field is called `Mail`, as on the other systems. 13.6 (Safari 16.6) had a similar fault: a field that stands before its label was called by its own content. A page with twelve fields, lists and switches now gives the same names on 13.6, 14.6.1, 15.6.1, 26.6.2 and 27.3.1; on 13.6 the lists and switches have them as `label`.

## macOS 15.6.1

Image `macos-15.6.1-v1-tools-ax`, VM `macos-15`. The user is the test user (`images/test-credentials.json`), Accessibility is on.

The order of Setup Assistant (recipe `setup-15.json`): greeting, language, country, data migration ("Set up as new"), languages and keyboard, Accessibility, Data & Privacy, **user** (earlier than Apple Account), Apple Account ("Set Up Later"), license, Location Services, time zone, analytics, Screen Time ("Set Up Later"), look, updates ("Only Download Automatically"), greeting. There were no screens for Siri, FileVault and Apple Intelligence; `fdesetup status` says `FileVault is Off`.

What is different from 13 and is taken into account in the code:

- The login window does not show "Restart" and "Shut Down"; it says "Your password is required to log in" instead.
- A click on the wallpaper pushes all windows aside and, the first time, shows the tip "Click Wallpaper to Show Desktop Items", which stayed as a window on the empty desktop. The image builder now writes to `com.apple.WindowManager`: `EnableStandardClickToShowDesktop = false`, `HasDisplayedShowDesktopEducation = true`.
- Accessibility is turned on in the same way as on 13.

Checked in a VM:

- The image was built from the installer without intervention in 13 min 45 s.
- A fresh clone: `viy start --wait` took 21 s to `guest_ready`, the user is logged in, the UDID is the same, `viy elements` answers.
- `viy-e2e`: `textedit` 5 of 5 rounds, `elements`, `tools` (`guest_ready` in 19.2 s): passed.

## macOS 26.6.2

The order of Setup Assistant (recipe `setup-26.json`): greeting, language, country, data migration, languages and keyboard, Accessibility, Data & Privacy, user, Apple Account ("Other Sign-In Options" → "Sign in Later in Settings"), license, **age** ("Adult"), Location Services, time zone, analytics, Screen Time (button "Set Up Later"), **FileVault** ("Not Now" and the confirmation "Continue"), look, updates ("Only Download Automatically"), greeting.

What is different from 15:

- The button of the greeting sits higher (y≈682 instead of 722) and, like the text, changes its language.
- The form for the user has a new layout. The coordinates of recipe 15 hit the wrong fields here, so recipe 26 clicks "Full Name" and then moves on with the Tab key.
- The titles of some screens are recognized with errors ("opuate Mac Automaticare"), so the screen about updates is recognized by its button.
- There are widgets on the desktop. The image builder turns them off: `com.apple.WindowManager StandardHideWidgets` and `StageManagerHideWidgets`.
- The greeting comes after a long black screen: the time for an "unknown screen" is now counted from the moment when something appears on it.
- Terminal takes more than 10 s to open the first time: the image builder waits 30 s and does not repeat the typing if the application is already in front.

Checked in a VM:

- The image was built from the installer without intervention in 15 min 27 s.
- A fresh clone: `viy start --wait` took 17 s to `guest_ready`, the user is logged in, the UDID is the same, `viy elements` answers, `fdesetup status` says `FileVault is Off`.
- `viy-e2e`: `elements` and `tools` (`guest_ready` in 16.1 s) passed. `textedit`: the first run failed with `FAILED textedit: round 1, typed text: not in 20 s`; the TextEdit window had no keyboard focus, and a transparent `Dock` window on layer 2006 lay over the whole screen. The next two runs of 5 rounds each passed completely, and on six fresh clones such a `Dock` window did not appear. The cause was not found.

**`guest_ready` came too early; this is fixed.** After the login the screen is still covered by a loading screen with a progress bar (a `loginwindow` window over the whole screen, layer 2006), although the guest tools already answer. An application opened during this time ended up under it and got the focus when it went away. Measured: `guest_ready` came 6.6 s before the loading screen disappeared on 26.6.2 and 11 s before on 15.6.1; 13.6 has no such screen. Now `viy` waits on all systems until the desktop can be seen: a repeated measurement showed `guest_ready` after the loading screen on both (26.5 s from the start on 26.6.2 and 26.1 s on 15.6.1).

## All scenarios on five systems

Two versions of the code that differ only in the scenarios themselves; the guest tools in all five images are from the first of them. Two VMs at a time, the display of the Mac off. The time is in seconds and includes the start of the VM.

| `viy-e2e` scenario | 13.6 | 14.6.1 | 15.6.1 | 26.6.2 | 27.3.1 |
|---|---|---|---|---|---|
| `elements` | 37 | 50 | 46 | 52 | 61 |
| `sight` | 54 | 68 | 76 | 85 | 92 |
| `commands` | 91 | 109 | 111 | 125 | 122 |
| `window` | 55 | 74 | 69 | 74 | 76 |
| `screen` | 35 | 47 | 43 | 54 | 64 |
| `waits` | 52 | 67 | 65 | 72 | 81 |
| `work` | 40 | 48 | 51 | 55 | 69 |
| `textedit` | 26 | 39 | 38 | 45 | 49 |
| `credentials` | 71 | 75 | 70 | 71 | 89 |
| `permissions` | 311 | 322 | 352 | 349 | 512 |
| `address` | 36 | 52 | 59 | 62 | 81 |
| `network` | 103 | 121 | 127 | 145 | 127 |
| `saved` | 106 | 139 | 149 | 147 | 128 |

- The table shows the last attempt. In the first pass nine of 46 failed. Seven were caused by equal VM names in two queues (`test-window-macos` for every macOS from 14 on), where one VM deleted the other; now the name contains the version of the image. Two were `window` on 15 and 26: macOS itself capitalised the first letter of "agent one", so the scenario now types "Agent one".
- `permissions` on 27.3.1 passed at the third attempt: the first time its VM was deleted by the other queue, which used the same name; the second time the screen of the VM froze ([test-library.md](test-library.md)).
- `address`, `network` and `saved` need the screen of the Mac to be unlocked, because otherwise a saved state can't be resumed. Their rows are from the code after the fixes (2026-12-25, 12:02–12:22): all 15 passed at the first attempt. Before the fixes `saved` failed on 14.6.1 and `network` on 13.6: the guest had no network yet after it was resumed ([saved-state.md](saved-state.md)).

## Privacy & Security

How it looks in `viy elements` (window 715×625, coordinates are left out). The sidebar is the same everywhere: `Outline "Sidebar"`, its items are `StaticText` with identifiers `#com.apple.…`.

To open a section directly (`/usr/bin/open` in the VM):

- Accessibility: `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`
- Full Disk Access: `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`
- Login Items & Extensions: `x-apple.systempreferences:com.apple.LoginItems-Settings.extension`

### macOS 15.6.1

**Accessibility.** `Window "Accessibility" #main`.

- `StaticText = "Allow the applications below to control your computer."`
- The list: `Outline` → `Row` → `Cell` → `StaticText #<Name>_Title = "<Name>"` and `CheckBox #<Name>_Toggle = 0|1 (press)`. After the guest tools are installed it has two rows: `ViyGuestTools` (1) and `viy-guest-daemon` (0).
- Below the list `Button "Add"` and `Button "Remove"` (the latter is disabled until something is selected).

**Full Disk Access.** `Window "Full Disk Access" #main`.

- `StaticText = "Allow the applications below to access data like Mail, Messages, Safari, …"`
- An empty list: `StaticText = "No Items"`. `Button "Add"`, `Button "Remove"`.

**Login Items & Extensions.** `Window "Login Items & Extensions" #main`.

- `Heading "Open at Login"`, a table (`Button "Item"`, `Button "Kind"` are its headers), `Button "Add"`, `Button "Remove"`.
- `Heading "Allow in the Background"`: `StaticText = "ViyGuestTools"`, `StaticText #background-detail-for-ViyGuestTools-app-login-items = "2 items: 1 item affects all users"`, `CheckBox #background-switch-ViyGuestTools = 1 (press)`.
- `Heading "Extensions"`: pairs of `StaticText` (the name and a list) and `Button "Show Detail"`.
- The page has `Add` and `Remove` twice, so `Button "Add"` is ambiguous: the first one is under "Open at Login".

**What asks for the password.**

| Action | Password |
|---|---|
| The switch in the list of Accessibility | yes |
| "Add" in Full Disk Access | yes, before the file is chosen |
| The switch of a background item that affects all users (ViyGuestTools) | yes |
| "Add" in "Open at Login" | no, the window for choosing a file comes at once (`Sheet #open-panel`) |

The password is asked for in **a sheet (`Sheet`) of System Settings itself**, not in a separate SecurityAgent window: `StaticText` "Privacy & Security" or "Login Items", `StaticText = "Enter your password to allow this."`, `TextField "Username"`, `TextField "Password" [secure]`, `Button "Modify Settings"`, `Button "Cancel"`.

### macOS 26.6.2

The same addresses and the same identifiers as in 15. The differences:

- The window is 723×625, the sidebar is `SidebarNavigationSplitView`, the switches are larger (38×18 instead of 26×16), the title of the page is a `StaticText` with the action `press`.
- **Accessibility:** as in 15, `#ViyGuestTools_Toggle` = 1 and `#viy-guest-daemon_Toggle` = 0.
- **Full Disk Access:** there is a row `siriactionsd` from the start (`#siriactionsd_Title`, `#siriactionsd_Toggle` = 0), not "No Items".
- **Login Items & Extensions:** `Heading "App Background Activity"` instead of "Allow in the Background"; `#background-switch-ViyGuestTools` is the same. "Extensions" now has a `RadioGroup` with `RadioButton "By App"` and `"By Category"`.

The password is asked for by the same things and in the same way as in 15: the switch in Accessibility, "Add" in Full Disk Access and the switch of a background application open a sheet of System Settings ("Privacy & Security" or "Login Items", `TextField "Password"`, `Button "Modify Settings"`). "Add" in "Open at Login" opens `Sheet #open-panel` without a password.
