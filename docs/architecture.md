# Architecture

```
 agent ──── viy mcp ─────┐
 person ─── viy <command>│   one Unix socket per VM, one protocol
 person ─── ViyVM.app ───┤
 tests ──── ViyTest ─────┘
                         │
              ViyVM Runner.app: one process per VM
              ├─ the VM, its screen, input, network, recording, saved state
              ├─ windows, events, elements, waiting
              └─ vsock: the guest calls, the host dials back
                         │
        ┌──────── in the VM ─────────┐
        ViyGuestTools.app     viy-guest-daemon
        session of the user   root
        windows, events, AX   commands, files, settings, updates
```

There is no central service. The programs find running VMs by their sockets, and a VM lives on when the program that started it ends.

## Programs

| Name | What it does | Bundle ID or identifier |
|---|---|---|
| `ViyVM.app` | The application: VMs, images, accounts, settings | `com.machscout.viyvm` |
| `viy` | The command line, and with `viy mcp` the MCP server | `com.machscout.viyvm.runner` |
| `ViyVM Runner.app` | The same `viy` as an application: one process for each VM, with its window | `com.machscout.viyvm.runner` |
| `viytest` | Library for pytest, in `Python/`. It talks to `viy` and to the socket of a VM | |
| `viy-ocr` | Reads text on pictures, in a process of its own | `com.machscout.viyvm.ocr` |
| `ViyGuestTools.app` | Guest tools in the session of the user | `com.machscout.viyvm.guest-tools` |
| `viy-guest-daemon` | Guest tools that run as root | `com.machscout.viyvm.guest-daemon` |
| `viy-e2e` | Checks on real VMs. Not a part of a release | `com.machscout.viyvm.e2e` |

## Modules

| Package | Module | What it holds |
|---|---|---|
| `Shared` | `ViyProtocol` | Frames, messages and types of the protocol. Used on both sides |
| `Host` | `ViyCore` | VM files, clones, identity, accounts, registry of images, client of a VM, texts of the interface |
| | `ViyRunner` | One VM: life cycle, screen, input, events, waiting, window |
| | `ViyNetwork` | Network control: DNS, TCP, UDP, rules, log, capture |
| | `ViyImageBuilder` | From an IPSW to an image: installing, recipes for the first start, permissions in System Settings |
| | `ViyMCP` | Tools for agents |
| | `ViyTest` | Library for UI tests; the only one that other projects use |
| | `ViyVMApp`, `viy`, `viy-ocr`, `viy-e2e` | The programs |
| `Guest` | `ViyGuestCore` | Link to the host, commands, windows, Accessibility |
| | `ViyGuestTools`, `viy-guest-daemon` | The programs |

New names follow the same pattern: what runs in the VM begins with `viy-guest-` or `ViyGuest`, and the rest of the name says what it
does. `Package.swift` in the root builds only `ViyTest` for other projects.

`ViyTest` and `viytest` have the same rules, each written in its own language. `Shared/Samples` holds cases that both have to pass; ViyTest
writes the answers. What needs `ViyCore` is done for viytest by the hidden command `viy test-machine`: it makes and removes machines, `ask`
answers questions about files and about what was read in a VM, `far` and `far-runner` lead to another Mac. `ViyCore/TestSteps` is what
ViyTest and this command share.

## Where a feature is

| Feature | Folders and files |
|---|---|
| Journal | `ViyCore/Journal`; `ViyRunner/Journal` writes one for each run of a VM, `ViyMCP` one for each agent. `HitLog` keeps which element a click went to, and by what it can be found again |
| Rules for agents | `ViyCore/Policy`. The runner holds them against each request (`Sorting.swift` has a line for every method), `ViyMCP/ToolPolicy.swift` for what happens without a runner. The rules lie in `policy.json` beside the VM; questions to the person in `run/questions` |
| Builds from Xcode | `ViyCore/Debug`: `XcodeProject` calls `xcodebuild`, `DebugRun` copies, starts and waits with requests that the runner knew already, `CrashStack` reads the report. Nothing in the guest tools |
| Tests from a journal | `ViyCore/MakeTest`: `TestMaker` makes steps, `SwiftTest` writes them down |
| `viy test` | `ViyCore/TestRuns`: runs `swift test` or pytest, each behind `TestTool`, reads what they tell and writes the report. ViyTest tells it whose turn it is. `TestMac` is one of the Macs that take part; the hidden `viy test-machine clean` deletes the VMs when `viy test` was killed |
| Time and tokens | `ViyCore/Usage`, from the journals and the transcripts of Claude Code |
| Conditions | `ViyRunner/Conditions`, `ViyGuestCore/Conditions`; capability `conditions.v1`. How it was before is kept in the VM, in `/private/var/db/com.machscout.viyvm.conditions` |
| A picture that stands still | `ViyRunner/Screen`: `PictureWatch` decides, `FrozenPicture` writes down what may tell why; `ViyCore/FrozenPictures.swift` keeps it. The guest tools draw something for it in `Drawing.swift`; capability `screen.draw.v1` |
| Changes of the system | `ViyRunner/System`, `ViyGuestCore/System`; capability `system.changes.v1`. Marks are in the VM, in `/private/var/db/com.machscout.viyvm.system-marks` |
| Updates of macOS | `ViyRunner/Updates`. The guest tools have no part of their own for it: commands as root and System Settings do it |
| Updates of applications | `ViyCore/TestSteps` reads the versions on this Mac and compares them, `ViyTest/AppUpdate.swift` works in the VM |
| Saved start | `ViyTest/SavedStart.swift`, `ViyCore/ReadyImage.swift`; `ready` in `viy.json` marks such an image and says what it was made from |
| Other Macs | `ViyCore/Macs` with the link over `ssh`, `FarCommands` of `viy`, `FarAccess` of `ViyMCP`. The hidden commands of `viy macs` are what one `viy` asks of another |
| `viy doctor` | `ViyCore/Doctor` |

## Files

The folder is `~/Library/Application Support/ViyVM`, or the one of `viy config home`:

```
images/<name>/   config.json  disk.img  nvram.bin  viy.json, and manifest.json when it is in a registry
vms/<name>/      the same, with lock, run.log and, when it is saved, the state; frozen/ holds what was kept when its picture stood still
builds/<name>/   images and VMs in the making, with build.log
ipsw/            macOS files from Apple
run/<name>.sock  the socket of a running VM
journal/         what was done in VMs, for 30 days
recordings/      films, pictures and records of packets without a name of their own
unpacked/        old versions of applications, unpacked for tests
xcode/           builds of Xcode projects for `viy debug`; always in this folder, not in the one of `viy config home`
far/             files on their way to a VM here from another Mac, and back
frozen/          what was kept about pictures that stood still, of VMs that are gone
policy.json      rules for new VMs; in vms/<name>/ those of a VM
```

`config.json` has the keys of Tart; what ViyVM adds is in `viy.json`. `settings.json` is always in Application Support.

## Rules of the design

- The guest connects to the host, and the two parts have separate links: when Accessibility hangs, commands and shutdown go on.
- The mode without Accessibility is a full mode. What could not be read is told as unknown, never guessed.
- Values of accounts go only through the virtual keyboard of the VM. The guest tools, logs and answers never get them, and ViyVM never
  turns on secure input itself.
- Permissions are given through System Settings, as a person does it; nothing is written into the databases of macOS.
- Only APIs of macOS are used for running VMs. A few private calls in the guest (events of windows) are loaded at run time and have a
  fallback.

Why it is so: [design of the first version](design/2026-12-23-first-version.md).
