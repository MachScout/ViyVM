# ViyVM: design of the first version

Date: 2026-12-23. Status: approved on 2026-12-23, refined after that by the [work plan](../plans/2026-12-23-first-version.md), section 1.

Marks: **[decision]** means that the owner decided it or agreed to it. **[proposal]** means a choice of mine that can be changed. The facts from the trial run are collected in Appendix A.

## 1. Why

ViyVM is a macOS virtual machine of our own, for testing applications and for the work of AI agents. An agent has to see what happens in the guest (windows, events, interface elements, the screen) and act there, without guessing the state from screenshots alone.

Why not ready-made tools: OSMates and Cua Driver read the Accessibility tree, but have no window events, no mode without Accessibility, no way to give TCC permissions, and no typing of credentials for third-party applications. Tart, UTM and VirtualBuddy do not offer such a channel from the host, and changes to them depend on other people's rules.

## 2. Goals, non-goals, anti-goals

### The first version can

1. Build its own macOS image from an Apple IPSW, with no manual work in the guest.
2. Clone it in seconds, start the clones and shut them down.
3. Take screenshots and send keyboard and mouse input from the host, also on the login screen.
4. Report the windows and events of the guest: a basic set without permissions; with Accessibility also the element tree, the focus and the titles.
5. Wait for a condition, with a timeout.
6. Work with VMs through MCP and the CLI with the same abilities. Building and deleting images and showing the window are available only in the CLI.
7. Carry the provisioning UDID over from one VM to another (the old way of creating a VM).
8. Type the login, email, password and one-time code of a saved account so that the agent does not see the values. **[decision]**

### Not in the first version

The design leaves room for these things, and their order is agreed:

1. Writing permissions into `TCC.db`, `authorizationdb` rules, an image with SIP turned off.
2. Limits on credentials: which accounts are available to which VM, application or site; external password managers.
3. Monitoring and degrading the network of the guest. Done after the first version: [design](2026-12-23-guest-network.md).
4. An SDK for automated tests without AI. The [design](2026-12-23-test-library.md) is approved.
5. Storage of images in a registry, maybe based on Tart. **[not decided yet]**
6. Intel hosts, Linux and Windows guests, guests older than macOS 13.

On 2026-12-23 the graphical application was moved forward, with a separate [design](2026-12-23-app.md). **[decision]**

### Anti-goals

- Ready-made images of other projects are not used. **[decision]**
- The guest must not need a change of TCC to be useful. The mode without Accessibility is a full mode, not an emergency one. **[decision]**
- An unknown state is not passed off as a known one. If something could not be read, the answer says so directly.

## 3. Constraints

- Guests: macOS 13 Ventura and later. **[decision]** The first version claims support for 13.6 and 27. For 14, 15 and 26 the code is the same, but until there are recipes for them they count as not checked.
- No minimum version of the host is set as a requirement. **[decision]** The technical lower limit is macOS 15 **[proposal]**: the official MCP SDK for Swift 1.0 requires it. Everything else that is needed came earlier: `VZMacKeyboardConfiguration` in 14.0, a screenshot of the program's own window without the Screen Recording permission in 14.4. We check only on 27.4. Newer APIs, such as `VZMacGuestProvisioningOptions` (27.0), are wrapped in an availability check.
- Apple silicon only.
- Apple allows two macOS VMs at a time on one host. An installation takes one of the places too. Going over the limit returns a clear error, `vm_limit`.
- Features first, then security. **[decision]** The minimum that is needed right away is described in section 11.

## 4. Approaches

| Approach | For | Against |
|---|---|---|
| **A. Our own runner on the public Virtualization.framework, our own guest tools (chosen)** | Screenshots and input from the host, a channel to the guest, control of the network in the future. We set the rules | We have to make the installation, the images and the life cycle ourselves |
| B. An agent in the guest on top of Tart, UTM and VirtualBuddy | Less code, works with existing VMs | The mode without Accessibility depends on somebody else's MCP, the network can't be controlled |
| C. An add-on to OSMates, or a fork of it | The runner, the agent and the element tree are ready | Dependence on a young beta. SkyLight and TCC go against its rules, a host with 26.4+ is needed |

The owner chose A. OSMates (MIT) and VirtualBuddy (BSD-2) remain a source of solutions; if code is borrowed, their licenses are followed.

The second choice is where the images come from. Ready-made images were rejected; **we build them ourselves from an IPSW**. **[decision]**

## 5. Architecture

```
 AI agent ── viy mcp (stdio) ─┐
 person ──── viy <command> ───┤  Unix socket of the VM, one protocol
 later ───── test SDK ────────┘
                              │
              viy run: one process per VM
              ├─ VM, screen, input, shutdown
              ├─ state: windows, events, references to elements
              └─ vsock: the host listens, the guest connects
                              │
        ┌─────────── guest ───┴───────────┐
        ViyGuestTools.app           viy-guest-daemon
        the user's session          root daemon
        windows, events, AX         shutdown, exec, files
```

### 5.1 Components

| Component | Responsible for | Not responsible for |
|---|---|---|
| `ViyCore` (library) | VM format, clones, identity, credentials, protocols, API types | Processes and interface |
| `viy` (CLI) | Commands, `viy mcp`, `viy run` | Has no logic of its own, everything goes through `ViyCore` or the socket of the VM |
| Runner (`viy run`) | One VM: life cycle, screen, input, event log, `wait_for` | Other VMs |
| `viy-ocr` | Text recognition on a screenshot, a separate process | Everything else |
| Image builder | IPSW → ready image | Work with clones |
| `ViyGuestTools.app` | Windows, events, AX in the user's session | Root operations, starting other programs |
| `viy-guest-daemon` | Shutdown, running commands, files, updates of the guest tools | Reading the interface |

There is no central daemon. **[proposal]** MCP and the CLI find running VMs by their sockets. The runner lives on when the MCP client has ended.

The language is Swift, built with SwiftPM, with separate packages for the host and the guest, because the minimum version of macOS is set for a whole package. The guest programs are built with macOS 13.0 as the minimum version. **[proposal]** SwiftPM itself neither signs nor packages, so a build script is needed that:

- signs `viy` with the entitlement `com.apple.security.virtualization` (it is needed both to run a VM and to read an IPSW);
- puts together `ViyGuestTools.app` and `viy-guest-daemon` and signs them with a Developer ID;
- makes a read-only disk image of them, "ViyVM Guest Tools".

### 5.2 Layout on disk

The root is `~/Library/Application Support/ViyVM`; another one can be set with `VIY_HOME` or `viy config home <path>`. For now it will be `/Volumes/External/ViyVM`.

```
images/<name>/   config.json  disk.img  nvram.bin  viy.json
vms/<name>/      config.json  disk.img  nvram.bin  viy.json  lock
ipsw/<build>/    *.ipsw  sha256.txt
run/<name>.sock
```

- `config.json` has the same keys as in Tart (`version`, `ecid`, `hardwareModel`, `macAddress`, `cpuCount`, `cpuCountMin`, `memorySize`, `memorySizeMin`, `display` and so on). This keeps the idea of storage through `tart` open. Our own data is in `viy.json`: origin, version of the guest tools, mode, build log.
- The runner holds a lock on a separate file, `lock`, which nobody rewrites or opens a second time in the same process. `config.json` is not suitable for this: an `fcntl` lock disappears as soon as the process closes any descriptor of that file. A second attempt to start gets the error `vm_in_use`.
- A new VM has by default 4 CPUs, 8 GB of memory and a sparse disk of 64 GB. **[proposal]**
- macOS limits the path of a Unix socket to 104 bytes. If a path in `run/` is too long, the socket is created in `$TMPDIR/viy/`, and its path is written to `run/<name>.path`.
- A clone is an APFS clone of the files (`clonefile`) with a new MAC address. The source has to be shut down: a copy of a running VM can lose the last writes. If the volume does not support cloning, the command stops and suggests `--full-copy`.

## 6. Building an image

```
viy image build ventura --ipsw 13.6 --accept-license
viy image build ventura --ipsw ./file.ipsw --ecid 0x1122334455667788 --accept-license
viy image build ventura --ipsw 13.6 --identity-from <folder of a VM> --accept-license
```

### 6.1 Identity

- **By default:** the hardware model from the IPSW and a new random ECID. **[decision]**
- **The old way:** model v1 and a given ECID are set *before* the installation, so the UDID `0000FE00-<ECID>` is known in advance. **[decision]** `--identity-from` reads the model and the ECID from a VM in the format of Tart, VirtualBuddy or our own. For all other tools there is `--ecid`. If the source has model v2, it is copied as it is, and the command warns that it is not proven that the UDID stays the same.
- Model v1 is put together from the fields `DataRepresentationVersion 1`, `PlatformVersion 2`, `MinimumSupportedOS 13.0.0`. No old VM is needed for this. macOS 27.3.1 from an IPSW can be installed on this model too: the UDID in the guest is `0000FE00-<ECID>`, and the account is created during the first start (checked on 2026-12-23).
- The test images of Ventura and macOS 27 have model v1 and the same ECID, so one UDID in the provisioning profile is enough. **[decision]**
- `VZMacHardwareModel.isSupported` is checked before the installation. If the host no longer supports v1, the build stops before the download.
- The identifier can be 60 or 68 bytes long (68 when ECID ≥ 2^63). We do not check the length, we check whether `VZMacMachineIdentifier` accepted it.
- A clone always gets a new MAC. What happens to the ECID depends on the hardware model:

  | | Model v1 (old) | Model v2 (new) |
  |---|---|---|
  | Two VMs with one ECID at the same time | allowed **[decision]** | forbidden, error `identity_in_use` **[decision]** |
  | ECID of a clone by default | the same, so that the UDID stays in the profile | new, so that the clones can run together **[proposal]** |
  | To change this | `--new-identity` or `--ecid` | `--keep-identity` |

  Before the start the runner compares the model and the ECID with those of the VMs that are already running. v1 clones with one ECID have the same serial number and Hardware UUID, so MDM and licensing services see one Mac. The help of the command describes this.
- `viy clone --new-identity` gives the clone a new ECID, `viy clone --ecid 0x…` a given one. Checked on 13.6 with model v1: the system boots, the UDID matches the new ECID, the Accessibility permission is kept. So the UDID can also be carried over into a ready image, without a new installation. For model v2 (macOS 27.3.1) a clone with a new ECID boots and works, but the UDID does not depend on the ECID: the guest creates it at the first start with a new identity, even if the ECID and the MAC are the same. After that it is constant: it is kept after a restart, and in clones made with `--keep-identity` from a VM that has already been started. If model v2 is needed for signing all the same, keep one VM that has been started before and clone it with `--keep-identity`; only one such clone can run at a time.

### 6.2 Stages

After each stage the VM is shut down, and its state is kept as an APFS clone. Until the guest tools are there, the builder shuts it down with `requestStop` and presses "Shut Down" in the dialog that appears; after that `viy-guest-daemon` does it. A build that failed goes on from the last successful stage.

1. **IPSW.** Download from Apple's servers, which goes on after an interruption; check of the size and the SHA-256. The catalog of versions is a small file in the repository (`ViyImageBuilder/Resources/catalog.json`), a part of the program. We do not trust the site ipsw.me about signing: for virtual Macs its mark is wrong.
2. **Installation** with `VZMacOSInstaller`.
3. **First start.**
   - Guests 27+: `VZMacGuestProvisioningOptions` (account and automatic login). The user is passed to the process of the VM through a pipe, so the password does not end up on the disk.
   - Guests 13–26: Setup Assistant is completed from the host by a recipe (6.3).
4. **Guest tools.** The disk "ViyVM Guest Tools" is attached to the VM read-only. The builder opens Terminal and types the install command and, once, the password. From then on `viy-guest-daemon` does the work.
5. **Settings** through `viy-guest-daemon`: automatic login; sleep, screen saver and screen lock turned off; time zone UTC; closed windows are not restored.
6. **Accessibility, if `--accessibility` is given.** `ViyGuestTools.app` brings up the system request, the builder turns on the switch in System Settings and types the password. SIP stays on. The permission is kept in clones, so it is given once.
7. **Check.** A clone boots, the guest tools answer, the capabilities match the expected ones. Only then is the image marked as ready.

The flag `--accept-license` is mandatory: it means that the user has accepted the macOS license. Without it the build does not begin.

The password of the account is generated if none is given, and is kept in the Keychain as the account `macos:<image>` (section 10). `viy.json` contains only this name, so clones use the same Keychain item.

### 6.3 Recipes for Setup Assistant

A recipe is data, not code: a list of rules "sign of a screen → action" for a major version of macOS (`ViyImageBuilder/Resources/setup-13.json`). Giving the Accessibility permission has stayed code (`AccessibilitySwitch.swift`): it relies on the window frames from the guest tools, not only on text.

- A screen is recognized by its text (Vision on the host), not by a timer.
- If a dialog is open, the button is looked for only inside it. In the trial run a search over the whole screen pressed the button of the same name under the dialog.
- Checkboxes that are on by default (analytics) are cleared, and the result is checked.
- Waiting screens (first start, "Setting up", creation of the account, an empty screen) are described in the recipe separately, each with its own time of up to 5 minutes.
- The same rule twice in a row without a change of the screen, or an unknown screen with text for 15 seconds, stops the build. The user gets a screenshot, the recognized text and the command to continue. The VM stays running, so that the screen can be passed by hand or by an agent.

## 7. Runner

### 7.1 Screen

- One interface, `ScreenSource`, with two implementations:
  1. **Main:** reading the `IOSurface` from the layer of `VZVirtualMachineView`, in a window that is never shown. About 15 ms, works while the host is locked. It relies on the undocumented structure of the view: among the sublayers we look for the layer whose `contents` is an `IOSurface`. The trial code (not kept) had a working example.
  2. **Fallback:** ScreenCaptureKit on our own window. It also captured a window that had never been shown. It did not work on a locked host whose display was asleep.
- At the start the runner takes a trial frame. If the main implementation gave no frame, it switches to the fallback and says so in `vm_state`.
- The display is 1280×800 without Retina by default: a pixel of a screenshot equals a point of the guest. **[proposal]** All coordinates in the API are pixels of the full screenshot, with the origin in the top left corner. If a scaled-down screenshot is returned, the answer contains the scale.
- `viy show <vm>` shows the window to a person, `viy hide` hides it.

### 7.2 Input

- Devices: `VZMacKeyboardConfiguration` and `VZMacTrackpadConfiguration`. The events are sent to the hidden view.
- Actions: click (left, right, double), move, drag, scroll, key combination, typing text.
- Typing expects the US layout. A character outside it gives the error `unmapped_character` with a list of the characters, and nothing is typed. For such text there is `set_value` through AX.
- Scrolling is given as the direction of movement through the content (`down` shows what is below). In a guest the "natural" direction is on by default, so the builder turns it off in the image, and the runner checks the sign of the scrolling during the tests.
- The actions of one VM are carried out one after another, even if there are several clients.

### 7.3 Life cycle

- States: `stopped`, `starting`, `running`, `guest_ready`, `stopping`, `failed`. `guest_ready` means that the session part of the guest tools has connected, and on macOS 27 also that the login has ended: the `loginwindow` window that covers the screen is gone, and the runner has clicked once on an empty place of the desktop.
- Shutdown: `viy-guest-daemon` runs `shutdown -h now`, the runner waits 30 seconds. If the guest has not shut down, an error is returned. A forced shutdown happens only with `force`, because it can lose the last writes. `requestStop` is not used here: it only shows a dialog in the guest.
- If the runner crashed, the next command sees a dead socket, removes it and shows the state `failed` with the end of the log.

## 8. Connection to the guest

- The host listens on vsock port 51900 **[proposal]**, **the guest connects by itself** and reconnects after a break (0.5–5 s). **[decision]**
- Two processes mean two separate connections. A failure of AX does not take away the ability to shut the VM down. **[decision]**
- Blocking I/O, reading and writing in separate threads. **[decision]**
- The transport is hidden behind an interface. In the first version only vsock works. The serial port `/dev/cu.virtio` has been checked and is added to the VM, but we do not run the protocol through it for now. **[proposal]**

### 8.1 Protocol

A frame: 4 bytes of length (big-endian), 1 byte of type, the contents. Type 0 is JSON of up to 16 MiB (the two outputs of a command, 1 MiB each, have to fit even when every byte has to be escaped), type 1 is a binary part of up to 64 KiB with the identifier of a stream. Files and screenshots are sent only with type 1; only the description of the stream goes into JSON. A greater length closes the connection.

```
hello     {proto:1, role:"session"|"root"|"client", version, os?, build?, user?, clientId?, capabilities:[…]}
welcome   {proto:1, capabilities:[…]}
request   {id, method, params}
response  {id, result} | {id, error:{code, message, details?}}
event     {type, ts, …}
```

- Capabilities are strings with a version: `windows.v1`, `events.sls.v1`, `ax.v1`, `exec.v1`, `files.v1`, `power.v1`, `tools.v1`, `session.v1` (the user, the screen lock, the secure field).
- Different versions of `proto` give a clear error and the advice to update the guest tools, not a silent failure.
- The connection is checked every 5 seconds. After three misses it counts as lost.

- Files and folders have their own vsock port (51901) and a separate connection for each copy, so a large file does not hold up events and commands. The guest connects by itself, and its first frame names the one-time code that the runner gave it in the request. Then come the description, the contents, the SHA-256 checksum and the answer of the receiver. Folders and applications go as a `tar` archive, which keeps links, permissions and attributes. The receiver writes next to the destination under a temporary name and renames when the checksum has matched. Names from the other side can't lead out of the folder.
- `viy tools update <vm>` sends `ViyGuestTools.app` through the same channel. Everything that runs as root (the daemon, the install script) is inside the application, so its signature covers it. `viy-guest-daemon` accepts only a signature of the same developer team that signed the daemon itself, and installs the package with a separate launchd job, because the installation stops the daemon.

Clients (MCP, CLI) talk to the runner in the same protocol through a Unix socket, with the role `client` and a `clientId` of their own.

## 9. State, events, elements

### 9.1 Two modes

| | Without Accessibility | With Accessibility |
|---|---|---|
| Screenshot, input, text recognition | yes, from the host | yes |
| Windows: owner, frame, layer, order | yes | yes |
| Opening, moving, resizing, closing, hiding | yes | yes |
| Active application, launch and exit | yes | yes |
| Titles, focus, sheets, menus | no | yes |
| Element tree and actions on elements | no | yes |

The mode is determined at run time, not by a setting. `vm_state` always shows what is available. A field that could not be read has the value `null` and a reason in `unavailable`.

### 9.2 Windows

- The identifier is `w<CGWindowID>`. The list comes from `CGWindowListCopyWindowInfo`, front to back.
- AX windows are matched with the list by process and frame. The private `_AXUIElementGetWindow`, if it is available, gives a candidate, which is checked all the same. An ambiguous match stays unmatched.

### 9.3 Events

A client sees normalized types, not SkyLight codes:

`app.launched`, `app.terminated`, `app.activated`, `window.opened`, `window.closed`, `window.moved`, `window.resized`, `window.hidden`, `window.shown`, `window.focused`, `window.title_changed`, `sheet.opened`, `menu.opened`, `menu.closed`, `session.locked`, `session.unlocked`, `guest.connected`, `guest.disconnected`, `events.gap`.

- Each event has `seq`, `ts`, `source` (`sls`, `ax`, `workspace`, `diff`) and the data of the window or the application.
- Moving and resizing are merged into one event after 150 ms of rest, with the first and the last frame.
- `ViyGuestTools.app` has to work as an application with `NSApplication.run` running: otherwise the SkyLight signals do not arrive. For the codes 804, 806, 807, 808, 811, 815 and 816 the list of windows is updated through `SLSRequestNotificationsForWindows` each time windows appear or disappear.
- The code 1326 means only that a window has disappeared from the screen. `window.closed` is sent when reading the frame has failed twice, with a pause of 100 ms in between. If the private call is not there, the full list from `CGWindowListCopyWindowInfo(.optionAll)` is checked. The event has a field `confirmed`: `false` if the closing could not be proven.
- The SkyLight symbols are loaded at run time. Event data of an unknown size is not parsed, it is written to the log.
- Every second the list of windows is compared with the previous one. This finds changes that came without a signal, and also works if the SkyLight codes are different on some version of macOS.
- The runner keeps the last 10,000 events. A client reads from its own cursor. If the cursor is out of date or the guest has reconnected, `events.gap` arrives, and the state has to be read again.

### 9.4 Elements

- `vm_elements` returns a flat list: `ref`, depth, role, name, value, states, actions, frame. The scope: the focused window (by default), a given window, a subtree or the whole screen.
- The default limits: depth 30, 500 elements, 5 seconds. If the list was cut, `truncated` shows it.
- The timeout of one AX call (250 ms) is set on the system-wide element, and a whole application has a separate limit of 1.5 s. An application that went over it is marked `unresponsive`, and reading goes on with the rest.
- The values of secure fields are never read.
- The scope `menu_bar` gives the menu of the active application. Closed submenus are not read, only marked with the state `submenu`: reading makes the application fill them, and on "File ▸ Share" it hangs for 10–18 s. The contents of a submenu can be read by its `ref`.
- If some part of the tree did not answer, `truncated` contains `no_answer`.
- In tables only the visible rows are taken. For Chrome `AXEnhancedUserInterface` is turned on, for Electron `AXManualAccessibility`. The first reading after that has a limit of 5 s, because the tree is still being built.
- Actions: `press`, `set_value`, `focus`, `scroll_to_visible`, `show_menu`. If the element does not support the action, `action_unsupported` is returned. For `scroll_to_visible` this is expected on older guests; then the agent scrolls with input from the host. The element is checked before the action; if it is gone or has become a different one, `stale_ref` is returned. After the action it is read again, with the result `changed`, `unchanged`, `gone` or `unknown`.

### 9.5 Waiting

`vm_wait_for` takes one condition or a list (`any`/`all`) and a timeout of up to 60 seconds, 10 by default:

- a window has appeared or is gone (by application, with Accessibility also by title);
- an element exists, is gone or has a given value;
- an event of a certain type;
- a text can be seen on the screen (recognition on the host, works without Accessibility);
- an application is running (with `active` also in front, that is, it gets the keyboard) or has ended. An application that is still launching does not count.

A condition that can't be checked without Accessibility (a title, an element) returns `accessibility_not_granted` at once. Otherwise "the window with the title X is gone" would wrongly come true immediately.

A condition on an event has the field `since` (a cursor). The MCP server itself fills in the cursor of the last answer to this client, so an event between the action and the wait is not lost. Without `since` only events after the call count.

A condition is checked at once, then on events and every 500 ms. The answer: `satisfied`, the time spent, the object that was found. A timeout is an ordinary answer, `satisfied: false` with the current state, not an error. Automated tests without AI will later be built on this mechanism.

## 10. Credentials

The scenario: an agent or a script finds an input field, names the value of an account that has to be typed into it, and gets the answer "typed". It does not see the value itself.

### 10.1 Storage

- One Keychain item per account: the service is `com.machscout.viyvm.credentials`, the item's name is the name of the account, the contents are JSON. **[decision]** about the Keychain and JSON, **[proposal]** about a separate item for each account: this makes them easier to change and delete.

  ```json
  {"login": "…", "email": "…", "password": "…", "totp": "otpauth://…", "pin": "…"}
  ```

- Any fields are allowed. `login` and `email` count as visible, `password` and all others as secret. For `totp` the current code is typed, not the secret.
- The macOS account is kept in the same way: `macos:<image>`. For a particular VM its name is simply `macos`.
- Accounts are managed only from the CLI: `viy credentials list | set <account> | import <file> | remove <account>`. Secrets are asked for without showing them on the screen, and are not passed as arguments. After `import` the command reminds the user to delete the file.
- The ordinary login Keychain is used. Access is tied to the signature of the program, so `viy` is signed with the same Developer ID in development too. Checked: a new build with the same signature reads the item without questions. A program with a different signature brings up the system window that asks for the Keychain password, even if the program asks not to show it. Therefore:
  - `viy` without the expected signature does not touch the Keychain at all and returns `keychain_unavailable`;
  - reading has a timeout of 5 s, so that the window or a locked Keychain does not stop the runner;
  - automated tests use a separate store in memory, not the user's Keychain.
- Only the runner reads the Keychain. The MCP server does not get the values.

### 10.2 Typing

`vm_type_credential {vm, account, field, ref?, submit?}`

**The value goes only through the keyboard of the VM.** **[decision]** The runner types it from the host with the virtual keyboard. The guest tools do not get it: not through vsock, and not through AX `set_value`, the clipboard, a file or `vm_exec`. Only one thing is needed from the guest: to say whether the focused field is suitable. There is no fallback through the guest agent: if the value can't be typed on the keyboard, it is not entered.

1. If `ref` is given, the guest puts the focus on this element through AX. Without `ref` the value goes into the field that the agent has activated itself, for example with a click. That is why the tool works without Accessibility too.
2. The guest reports where the focus is (table below). If the field is not suitable, **nothing is typed**, and the answer explains why.
3. The runner selects the contents of the field (Cmd+A) and types the value on the keyboard. `submit` adds Return.
4. Before each character the runner asks the guest whether the focus is still in place. If it has moved to another field or application, the typing stops, and the result is `interrupted`. At most one character, the one that is already on its way, can get into the wrong field.
5. The answer: `typed`, the application, the name of the field, whether it was secure. Neither the value nor its length.

| What is typed | Condition with Accessibility | Condition without Accessibility |
|---|---|---|
| `password` and other secrets | the focus is in an `AXSecureTextField` **and** secure input is on | secure input is on |
| `login`, `email`, a `totp` code | the focus is in a field that can be edited | not checked |

- Secure input can be seen without any permissions through `IsSecureEventInputEnabled()`, and the process that owns the field through `IOConsoleUsers`. Checked on a password field in Safari and on the lock screen.
- **ViyVM never turns on secure input itself, neither in the guest nor on the host.** **[decision]** It changes the behavior of the whole system. The password field itself turns it on, and we only read the state. If the field has not turned it on within 1.5 s after it got the focus, the secret is not typed.
- The focused element is read through the active application (`AXUIElementCreateApplication`), not through the system-wide element: in the trial that one returned the error -25204.
- On the login screen, when there is no session yet, `viy-guest-daemon` reports the state. macOS 27 turns on secure input before the field begins to accept keys, so the runner waits 2 s and asks again.
- After Cmd+A the runner waits 250 ms: the program selects the contents with a delay, and a first letter typed right away would be selected too and lost.
- On the lock screen and in the system's password requests the field may not be reported. Then it is enough that `loginwindow` or `SecurityAgent` holds secure input.
- Without Accessibility a move of the focus is seen by a change of the application, of the owner of secure input, or of the front window. A move between two password fields in one window can't be noticed.
- Without Accessibility a `totp` code and a login are typed without a check of the field. If less than 3 s are left until the code changes, the runner waits for the new one.
- Some password fields do not turn on secure input, for example in a terminal. Only a person can allow typing there, for a single account: `viy credentials set <account> --allow-visible`.
- A character outside the US layout stops the typing before the first key press. The answer says only that the value can't be typed, without the character itself.

### 10.3 Keeping the value from coming back to the agent

- While a value is being typed, `ViyGuestTools.app` checks only the role of the field and the state of secure input, and does not read its contents. Secure fields are never read. The guest agent can see a login or an email in an ordinary field later, when a client asks for the elements of that window.
- Values are replaced in the answers on the host, so the guest does not know what to look for. The runner remembers the values typed into this VM and replaces them with `‹onedrive.password›` in all text answers: elements, titles, events, recognized text, the output of `vm_exec`. Values shorter than 4 characters and the login of the `macos` account are not replaced: the login is in every path to the home folder.
- Only the fact of typing is written to the log: the account, the field, the application.
- **Screenshots are not masked.** The system shows passwords as dots, but a login and an email can be seen after they are typed. If "show password" is pressed in the field, the password can be seen too.
- An agent can have a password typed into any secure field of this VM, also on a fake site. Limits by application and site come at the security stage. Until then it is better to keep only test accounts.

### 10.4 Where the idea comes from

OSMates (`vm_sign_in`) keeps the password of the machine in the Keychain and types it from the host, but only for the account of the VM itself. On macOS it can't tell that the screen is locked, so the agent has to say so itself. We take the same principle, "never type blindly", and the check of the secure field removes this limit and makes it possible to work with any account.

## 11. MCP and CLI

| MCP tool | What it does |
|---|---|
| `vm_list` | Images and VMs with their state |
| `vm_clone`, `vm_start`, `vm_stop`, `vm_delete` | Life cycle |
| `vm_state` | Mode, display, active application, windows |
| `vm_screenshot` | The whole screen, a window or an area |
| `vm_input` | A list of input actions, one after another |
| `vm_elements`, `vm_element_action` | The tree and actions (needs Accessibility) |
| `vm_events` | Events from a cursor, with a filter |
| `vm_wait_for` | Waiting for a condition |
| `vm_credentials` | The names of accounts and the fields they have, without values |
| `vm_type_credential` | Type a field of an account into an input field |
| `vm_exec`, `vm_copy` | A command in the guest, files there and back |

- The model gets events without asking: each MCP answer about a VM contains up to 20 new events for this client, the number of the rest, and a cursor. The cursor moves only past events that were shown. In the CLI only `viy events` shows events (`--since <cursor>` works there and in `viy wait`). Active MCP notifications come later. **[decision]**
- The CLI has the same actions, and `--json`. Building images is available only in the CLI, because it takes long.
- `vm_exec` and `vm_copy` are a **[proposal]** of mine: without them an agent can't put the application to be tested into the guest. Commands are started by `viy-guest-daemon` as the user of the session, not by `ViyGuestTools.app`. Otherwise the started programs inherit its Accessibility permission (checked), and a test of permissions gives false results. Running as root is not available in the first version.
- A command runs inside the user's GUI session (through `launchctl asuser` and a change of user), so that `open` and the services of the session work. The result: the exit code, stdout and stderr of up to 1 MiB each, and whether the time ran out.
- `vm_copy` writes files as the user of the session. On the host the agent can name any path that the user has access to: a list of allowed folders is put off until the security stage.
- macOS stops the first read from Desktop, Documents or Downloads of the guest with a permission request on the screen of the VM. This is the guest's own protection, and ViyVM does not get around it; the descriptions of the tools warn about it. Management of permissions comes at the TCC stage.
- `vm_delete` deletes only VMs that are shut down, from `vms/`. Only the CLI deletes images.

### Errors

Each error has a code, an explanation and a hint. The main ones: `vm_not_found`, `vm_in_use`, `vm_limit`, `guest_not_connected`, `identity_in_use`, `accessibility_not_granted`, `stale_ref`, `action_unsupported`, `unmapped_character`, `credential_not_found`, `keychain_unavailable`, `not_secure_field`, `no_editable_field`, `capture_failed`, `timeout`, `tools_outdated`.

### Minimum security of the first version

- Sockets are open only to the current user (0600 in a folder with 0700).
- Data from the guest counts as untrusted: limits on lengths, checks of types, paths from the guest are not used on the host.
- Text typed through `vm_input` is not written to the log.
- The guest tools are signed with the owner's Developer ID. A constant signature is needed so that the Accessibility permission survives an update. **[proposal]**

## 12. Testing

- **Unit tests:** frames and the handshake (a break, a length that is too large, a different version), identity (60 and 68 bytes, model v1), the choice of a button in a dialog, the rules for credentials (which field may go where), the replacement of values in answers, TOTP codes with the examples from RFC 6238, normalization of events on recorded traces, the logic of waiting.
- **Recipes:** saved screenshots of each Setup Assistant screen are run through the recognition and the rules without a VM.
- **On a real VM:** a script clones an image, starts it, opens TextEdit, types text, moves and closes the window, checks events, elements, `wait_for`, `exec`, shuts the clone down and deletes it. It is run for images with Accessibility and without it.

### Readiness criteria

1. `viy image build` gives a ready image of Ventura 13.6 and an image of macOS 27 without any action by a person.
2. From `vm_start` of a clone to `guest_ready` no more than 20 seconds pass on this Mac (it was 12 in the trial run). **Not met on macOS 27:** 28–29 s, because the login of the system itself takes that long ([stage 5](../results/mcp-and-files.md)).
3. The script on a real VM passes 20 times in a row in both modes.
4. Claude Code, through MCP, completes the scenario "open TextEdit, type, save, check the file" at least 9 times out of 10 in each mode.
5. An image of 13.6 with a given ECID, and an image of 27 with model v1 and a given ECID, show the expected UDID in the guest.
6. Screenshots and input work while the screen of the host is locked and the display is asleep.
7. An agent logs in to a test form in Safari and unlocks the screen of the VM with saved accounts in both modes. An attempt to type a password into an ordinary field types nothing. The value of the password is not in the MCP answers, not in the logs, and not in any frame of the protocol between the host and the guest.
8. Two VMs with model v1 and one ECID run at the same time; for v2 the second one does not start.

Versions 14, 15 and 26 are supported by the same code, but the recipes for them are added after the first version. **[proposal]**

## 13. Order of work

1. `ViyCore`, runner, CLI: clone, start, screenshot, input, shutdown. The basis for the work is the image `/Volumes/External/ViyVM/images/ventura-13.6-ready` from the trial run (the format from 5.2, without `viy.json`; the password is in `test-credentials.json` next to it). It contains the trial agent `~/Library/LaunchAgents/com.machscout.viyvm.diag.plist` and `~/viy`; they have to be removed first of all.
2. The script for building and signing, the protocol, the guest tools, windows and events without permissions. Also here: a check that a process started by `viy-guest-daemon` in the user's session does not have the Accessibility permission.
3. AX: elements, actions, events of focus and titles.
4. Credentials: Keychain, check of the field, typing, replacement of values.
5. `wait_for`, `exec`, files, MCP.
6. The image builder for 13.6, then for 27.

Each step ends with a check on a real VM. The code of the trial run does not go into the product and was not kept.

## 14. Risks and what is not checked

| What | What can go wrong | What we do |
|---|---|---|
| Reading a frame from the layer of `VZVirtualMachineView` | Can break with an update of the host | ScreenCaptureKit as the fallback, a trial frame at the start |
| SkyLight codes on 14, 15, 26, 27 in the guest | Events may differ | Comparison of the list every second, a check on each version |
| Recognition misses small separate text, for example lone digits | The condition "text on the screen" may not come true | Describe the limit in the help; where AX is available, advise a condition on an element |
| The first text recognition after an installation takes up to a minute, because the system prepares the model | The first condition "text on the screen" may run out of time | A separate program, `viy-ocr`, which seldom changes; a warm-up while the VM starts |
| Time zone: `systemsetup` did not work, we don't know why | The guest stays on Pacific time | Try other ways from `viy-guest-daemon`; the build does not fail because of this, it warns |
| Two VMs of model v1 with one ECID | Apple advises against it, though it worked for the owner | Allowed only for v1, `--new-identity` |
| State of the secure field on the login screen, before the login | Checked only on the lock screen | Check it in step 4; if `viy-guest-daemon` does not see it, typing is allowed when the process is `loginwindow` |
| Model v1 on future hosts | The old way stops working | A check before the installation |
| Change of the ECID with model v2 | Checked: the clone works, but the UDID is new each time | For signing, clone a VM with `--keep-identity` |

## 15. Left to the implementer

The split into files and SwiftPM targets, the format of the recipe file, the library for MCP and for parsing arguments, the structure of the logs, the look of the CLI.

## Appendix A. What the trial run showed

Host macOS 27.4 (M1 Pro), guest Ventura 13.6 from an IPSW, SIP on, unless stated otherwise.

- The installation took 209 seconds, the system takes 14 GB.
- Setup Assistant was completed entirely from the host, by recognized text.
- A clone logs in by itself, the agent answers after 12 seconds.
- The UDID in the guest matched `0000FE00-<ECID>`.
- vsock: 0.04–0.13 ms there and back, 64 MiB without damage. The serial port works in both directions (checked on an image of 13.7.4).
- Window events and the list of windows work without permissions. There are no titles in the list.
- The tree of TextEdit, 46 elements, was read in 47–57 ms. The Accessibility permission was given from the host through System Settings, and it was kept in a clone.
- Screenshots and input work on the login screen (13.7.4) and with a locked host.
- Secure input and the owner of the field can be seen without permissions (Safari, the lock screen). With Accessibility the role of the field is read through the active application.
- `systemsetup -settimezone` did not change the time zone; the reason was not found.
