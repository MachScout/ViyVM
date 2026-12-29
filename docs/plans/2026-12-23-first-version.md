# ViyVM, first version: work plan

Date: 2026-12-23. Status: for approval. Basis: the [approved design](../design/2026-12-23-first-version.md), below called "the design", with the number of its section.

**Result:** `viy` builds a macOS image from an IPSW, clones and starts VMs, and gives an agent the screen, input, windows, events, elements and typing of credentials over MCP and the CLI.

**How we work:** six stages, each of which gives something that can already be used. Inside a task the order is always the same: a test that fails → code → the test passes → a check on a VM, if one is given → commit. A stage ends with its check on a real VM. Until that passes, we don't start the next one.

## 1. Refinements to the design

1. **Host from macOS 15, not 14.4.** The official MCP SDK for Swift 1.0.0 needs macOS 15. The older line 0.12 works on 13–14, but a new product had better not start with it. As agreed, we check only on 27.4.
2. **Three SwiftPM packages instead of one.** The minimum macOS version is set for a whole package, and the guest needs 13, the host 15. A trial build of this split with the SDK was made: the guest program has `minos 13.0`, the host program builds.
3. **The focus is checked before each character of a credential**, not only reported when it changes. A request to the guest over vsock takes a fraction of a millisecond. If the focus slips away in the middle of typing, at most the character that is already on its way can get into a wrong field.
4. **The login of the account `macos` is not replaced in answers.** It is in every path (`/Users/admin/…`), and replacing it would break the results of `vm_exec`. The password is always replaced.

## 2. Structure

```
Shared/   (macOS 13)  ViyProtocol       frames, messages, data types of the protocol
Guest/    (macOS 13)  ViyGuestCore      shared: vsock client, reconnecting
                      ViyGuestTools     application of the session
                      viy-guest-daemon  root daemon
Host/     (macOS 15)  ViyCore           VM format, clones, identity, credentials, socket client
                      ViyRunner         VM, screen, input, events, waits
                      ViyImageBuilder   IPSW, installation, recipes, settings
                      ViyMCP            MCP tools
                      viy               CLI: parsing of arguments, and calls
                      viy-ocr           text recognition, a separate process
                      viy-e2e           scenarios on a real VM
recipes/              setup-13.json, accessibility-13.json …
scripts/              build.sh, sign.sh, guest-tools.sh, live.sh
docs/
```

Dependencies: `modelcontextprotocol/swift-sdk` 1.0.x, `apple/swift-argument-parser` 1.8.x. The guest has no external dependencies. The tests use Swift Testing and the Swift 6 language mode.

## 3. Rules for all tasks

- **Secrets.** Values of credentials don't get into logs, arguments of processes, error messages, the output of tests or frames of the protocol with the guest. The type `Secret` prints as `‹secret›` and has no `Codable`.
- **Tests don't touch the user's Keychain.** They work with `InMemoryCredentialStore`. The real Keychain is checked once, by hand, after a warning that a system window may appear.
- **Real VMs.** Scenarios work only with clones whose name starts with `test-`, and delete only those. No more than two VMs at a time: that is the limit of macOS.
- **On the external disk** we write only to `/Volumes/External/ViyVM`.
- **Data from the guest is not trusted:** we check lengths, types and ranges of numbers. A path from the guest never becomes a path on the host.
- The virtual machine, the window and the view live on the main actor. Sockets are blocking, with separate threads for reading and writing.
- Every error for a client has `code`, `message` and `hint`. The codes are those of section 11 of the design.
- One scenario on a VM fits into about a minute. Independent scenarios run in parallel on two clones.

## 4. Common types

All tasks use these names.

```swift
// ViyProtocol
enum Frame { case json(Data); case chunk(stream: UInt32, Data) }   // an empty chunk ends the stream
struct FrameDecoder { mutating func push(_ d: Data) throws -> [Frame] }
struct Hello, Welcome, Request, Response, WireError                 // JSON, proto = 1
struct Capability: RawRepresentable                                 // "windows.v1", "ax.v1" …
struct WindowInfo { id, pid, app, bundleID, title: String?, frame, layer, onScreen, focused: Bool? }
struct ElementInfo { ref, depth, role, name, value, states, actions, frame }
struct FocusInfo { pid, app, secureInput: Bool, role, subrole, editable: Bool?, label, token }
struct VMEvent { seq, ts, type, source, app?, window?, details }

// ViyCore
struct VMBundle { url; config: VMConfig; meta: VMMeta }             // config.json + viy.json
enum MachineIdentity { static func v1Model() -> Data; static func identifier(ecid: UInt64) -> Data; static func udid(ecid:) -> String }
protocol CredentialStore { func names() throws -> [CredentialSummary]; func secret(_ account: String, _ field: String) throws -> Secret }
final class VMClient { func call<R>(_ method: String, _ params: some Encodable) throws -> R }

// ViyRunner
protocol ScreenSource { func frame() throws -> CGImage }
protocol InputSink { func perform(_ a: [InputAction]) async throws }
protocol GuestLink { func call<R>(_ role: GuestRole, _ method: String, _ params: some Encodable, timeout: Duration) async throws -> R }
```

Methods of the protocol:

| Who answers | Methods |
|---|---|
| `ViyGuestTools` | `windows.list`, `elements.get`, `element.act`, `focus.get`, `focus.set`, `ax.request` |
| `viy-guest-daemon` | `session.get`, `power.shutdown`, `exec.run`, `files.put`, `files.get`, `settings.apply`, `tools.update` |
| Runner, for clients | `vm.state`, `vm.screenshot`, `vm.input`, `vm.elements`, `vm.element_action`, `vm.events`, `vm.wait_for`, `vm.type_credential`, `vm.exec`, `vm.copy`, `vm.stop`, `vm.show`, `vm.hide` |

## 5. Stage 1. A VM starts, its screen can be seen, input works

| No. | Task | Files | What the tests check |
|---|---|---|---|
| 1.1 | Repository, three packages, `.gitignore`, `scripts/build.sh` and `sign.sh` (Developer ID, the entitlement `com.apple.security.virtualization`) | `*/Package.swift`, `scripts/` | The build, `codesign --verify`, the entitlement is there, `minos` of the guest is 13.0 |
| 1.2 | Frames and messages of the protocol | `Shared/Sources/ViyProtocol/{Frame,Messages,Types}.swift` | Frames cut byte by byte, several frames together, a length over the limit, an unknown type, another version of `proto` |
| 1.3 | VM format: reading and writing of `config.json`, `viy.json`, `VIY_HOME`, the file `lock` | `ViyCore/{VMBundle,VMConfig,Home,VMLock}.swift` | Unknown keys of `config.json` are kept; a second `lock` gives `vm_in_use`; damaged JSON gives a clear error |
| 1.4 | Identity: model v1, ECID, UDID | `ViyCore/MachineIdentity.swift` | The bytes of v1 match the sample; an ECID ≥ 2^63 (68 bytes) is accepted; UDID `0000FE00-…` |
| 1.5 | Clone: `clonefile`, a new MAC, the ECID rule for v1 and v2, `--new-identity`, `--keep-identity`, `--ecid`, `--full-copy` | `ViyCore/Cloner.swift` | The whole table of 6.1 of the design; cloning a running VM is refused; an interrupted clone leaves no half-made folder |
| 1.6 | Runner: VM configuration, a hidden window and view, a serial port in reserve, 1280×800 without Retina, states, App Nap prevented, the log `vms/<name>/run.log` | `ViyRunner/{VMHost,VMConfiguration,Lifecycle}.swift` | Transitions between states; `vm_limit` from the error of Virtualization |
| 1.7 | Screen: `LayerScreenSource`, `WindowScreenSource`, a trial frame, cropping, scale | `ViyRunner/Screen/` | Choice of the source, coordinates after scaling and cropping |
| 1.8 | Input: US layout, key combinations, click, drag, scroll, a queue of actions | `ViyRunner/Input/` | Every US character; `unmapped_character` before the first key press; the sign of scrolling |
| 1.9 | Socket of the runner and `VMClient`; `viy start` starts `viy run` as a separate process | `ViyRunner/ClientServer.swift`, `ViyCore/VMClient.swift` | Permissions 0600/0700, a long socket path, a dead socket after a crash, `identity_in_use` for v2 |
| 1.10 | CLI: `list`, `clone`, `start`, `stop --force`, `delete`, `show`, `hide`, `screenshot`, `input`, `config home` | `Host/Sources/viy/` | Parsing of arguments, `--json`, deleting a running VM is refused |
| 1.11 | Working image: clone `ventura-13.6-ready`, remove `com.machscout.viyvm.diag.plist` and `~/viy` through Terminal, save it as `ventura-13.6-base` | `viy-e2e/PrepareBase.swift` | After a restart the trial agent is gone |

Reference: `runner.swift` (`surf`, `keymap`, `mouse`, `scroll`) of the trial code (not kept). Until there is `viy-guest-daemon`, a VM is shut down with `requestStop` and the button "Shut Down".

**Check of the stage:** `viy clone` → `start` → open TextEdit through Spotlight, type a line, take a screenshot, recognize this line in it → shut down → delete. Separately: the same with the host locked and its display asleep; two v1 VMs with one ECID at the same time.

## 6. Stage 2. Guest tools, windows and events without permissions

| No. | Task | Files | What the tests check |
|---|---|---|---|
| 2.1 | Vsock: a listener on the host (51900), a client in the guest, handshake, `tools_outdated` for another version, a check of the connection, reconnecting | `ViyRunner/GuestServer.swift`, `ViyGuestCore/HostLink.swift` | A break in the middle of a frame, three misses, connecting again; tests through `socketpair` without a VM |
| 2.2 | Package of the guest tools: `/Applications/ViyGuestTools.app`, `/usr/local/libexec/viy-guest-daemon`, LaunchAgent and LaunchDaemon, `install.sh`, a disk image | `scripts/guest-tools.sh`, `Guest/Install/` | Signatures, permissions of files, installing again over the old one |
| 2.3 | `viy-guest-daemon`: `session.get`, `power.shutdown`, `settings.apply` (sleep, screen saver, lock, scrolling, restoring of windows, time zone) | `Guest/Sources/viy-guest-daemon/` | An unknown method and parameters that are too large are refused |
| 2.4 | **Early check of a risk:** a process started by `viy-guest-daemon` in the user's session opens an application with `open` and does **not** have the Accessibility permission | `Guest/Sources/viy-guest-daemon/UserProcess.swift` | On a VM: `AXIsProcessTrusted() == false`, `open` works |
| 2.5 | List of windows | `ViyGuestTools/Windows.swift` | Order, layers, a missing title → `null` and the reason in `unavailable` |
| 2.6 | Events of SkyLight, `NSWorkspace`, locking of the session (`session.locked`, `session.unlocked`), and a comparison every second | `ViyGuestTools/{SkyLight,WorkspaceEvents,WindowDiff}.swift` | Data of an unknown length is not parsed; a missing symbol does not crash the program |
| 2.7 | Normalization: 150 ms of rest for movement, confirmation of closing, the field `confirmed` | `ViyGuestCore/EventNormalizer.swift` | Recorded traces of the trial run → the expected events, without duplicates from different sources |
| 2.8 | Event log in the runner: 10,000 events, cursors, `events.gap`; `vm.state`, `vm.events` | `ViyRunner/EventLog.swift` | An outdated cursor, the guest connecting again, the filter |

Reference: `guest.swift` of the trial code (not kept). launchd starts the application, so we check separately that the Accessibility permission belongs to `ViyGuestTools.app` itself and works after a restart.

**Check of the stage:** open, move, resize and close a window of TextEdit. Compare the events with the list of windows. Kill `ViyGuestTools`: the VM can still be shut down through `viy-guest-daemon`, and the application connects again by itself.

## 7. Stage 3. Accessibility

| No. | Task | Files | What the tests check |
|---|---|---|---|
| 3.1 | Walking the tree with limits, timeouts, `truncated` and `unresponsive`; secure fields without values | `ViyGuestTools/AX/TreeReader.swift` | Walking a fake tree: depth, number of elements, a cycle, an application that hangs |
| 3.2 | References to elements, `stale_ref` | `ViyGuestTools/AX/RefTable.swift` | An element is gone or has become another one, old references are pushed out |
| 3.3 | Actions, and reading again after them | `ViyGuestTools/AX/Actions.swift` | `changed`, `unchanged`, `gone`, `unknown`, `action_unsupported` |
| 3.4 | Matching AX windows with the list, events of the focus, titles, sheets, menus | `ViyGuestTools/AX/{WindowMatch,AXEvents}.swift` | Two identical windows stay unmatched |
| 3.5 | Chrome and Electron: switching the tree on, a limit of 5 s | `ViyGuestTools/AX/BrowserSupport.swift` | The flag is set once per process |
| 3.6 | `ax.request`, and giving the permission from the host through System Settings by a recipe | `recipes/accessibility-13.json`, `ViyImageBuilder/AccessibilityGrant.swift` | The rules on saved screenshots |
| 3.7 | `vm.elements`, `vm.element_action` in the runner and the CLI | `ViyRunner/ElementMethods.swift` | `accessibility_not_granted` without the permission |

Reference: `axq.swift` of the trial code (not kept). Outcome: a second image, `ventura-13.6-ax`.

**Check of the stage:** find the text field of TextEdit, change its value, press a menu item, get the events of the title and the focus. Read the tree of a page in Safari and Chrome. The permission works in a clone.

## 8. Stage 4. Credentials

| No. | Task | Files | What the tests check |
|---|---|---|---|
| 4.1 | `Secret`, the model of an account, `KeychainCredentialStore`, `InMemoryCredentialStore`, a check of the program's own signature, a timeout of 5 s | `ViyCore/Credentials/` | `Secret` is neither printed nor encoded; without the signature `keychain_unavailable`, and the Keychain is not asked |
| 4.2 | `viy credentials list, set, import, remove`, `--allow-visible`; the name `macos` → `macos:<image>` | `Host/Sources/viy/Credentials.swift` | Values are entered without being shown, and are neither in arguments nor in the output |
| 4.3 | TOTP | `ViyCore/Credentials/TOTP.swift` | Examples from RFC 6238 |
| 4.4 | `focus.get`: secure input, the process that owns the field, the role through the active application; the same from `viy-guest-daemon` on the login screen | `ViyGuestCore/SecureInput.swift`, `ViyGuestTools/AX/Focus.swift` | Parsing of `IOConsoleUsers`; on a VM, the login screen before login |
| 4.5 | The rule "which field may go where" | `ViyRunner/Credentials/FieldPolicy.swift` | The whole table of 10.2 of the design, with Accessibility and without |
| 4.6 | `vm.type_credential`: focus, check, Cmd+A, typing with a check before each character, `submit` | `ViyRunner/Credentials/CredentialTyper.swift` | A change of the focus at every position → `interrupted`; a character outside US → nothing is typed |
| 4.7 | Replacing values in the answers of the runner | `ViyRunner/Credentials/Redactor.swift` | Nested JSON, events, OCR, `exec`; short values; `macos.login` stays |

**Check of the stage:** logging in to a test form in Safari and unlocking the screen of the VM, in both modes. An attempt to type a password into an ordinary field types nothing. After the run we search for the test value in all logs, answers of MCP and recorded frames of the protocol with the guest: there must be zero matches. After the import the file `test-credentials.json` is deleted only with the owner's permission.

## 9. Stage 5. Waits, commands, files, MCP

| No. | Task | Files | What the tests check |
|---|---|---|---|
| 5.1 | Text recognition on the host (the basis was made in stage 1) | `viy-ocr/main.swift`, `ViyCore/TextRecognizer.swift` | Saved screenshots, coordinates |
| 5.2 | `vm.wait_for`: conditions, `any`/`all`, `since`, timeout | `ViyRunner/Wait/` | A condition that holds at once; an event between the action and the wait; a condition without the permission → `accessibility_not_granted`; a timeout as `satisfied: false` |
| 5.3 | `exec.run` as the user of the session, limits of output and time | `viy-guest-daemon/Exec.swift` | Output over 1 MiB, a timeout, child processes are ended |
| 5.4 | Files both ways as streams, SHA-256, a temporary file and renaming | `viy-guest-daemon/Files.swift`, `ViyRunner/FileTransfer.swift` | A break, no space left, symbolic links |
| 5.5 | `viy tools update` with a check of the signature | `viy-guest-daemon/ToolsUpdate.swift` | Somebody else's signature is refused, the Accessibility permission stays after the update |
| 5.6 | MCP server: 16 tools, a description of each, events and the cursor in answers, a screenshot as an image | `Host/Sources/ViyMCP/` | Schemas, events are neither lost nor repeated, an error with a code and a hint, a clean end after stdin is closed |
| 5.7 | CLI for the other actions: `state`, `elements`, `act`, `events --since`, `wait`, `type-credential`, `exec`, `copy`, `tools update` | `Host/Sources/viy/` | The same fields as in MCP, exit codes |
| 5.8 | Instructions for connecting to Claude Code | `README.md` | Followed word for word on this Mac |

In a trial the server on SDK 1.0.0 answered a call while stdin was open, but lost the answers when stdin was closed right after the request. In 5.6 we check this separately.

**Check of the stage:** Claude Code over MCP passes "open TextEdit, type, save, check the file" at least 9 times out of 10 in each mode. In parallel the script `viy-e2e` passes 20 times in a row in both modes.

## 10. Stage 6. Image builder

| No. | Task | Files | What the tests check |
|---|---|---|---|
| 6.1 | **Early check of the risks on macOS 27:** `VZMacGuestProvisioningOptions`, model v1 together with it, a change of the ECID in an installed v2 system | `viy-e2e/Trial27.swift` | The result is written into the design before the other tasks start |
| 6.2 | Catalog of IPSW files, a download that can go on, SHA-256 | `ViyImageBuilder/Catalog.swift` | A break, a hash that does not match, not enough space |
| 6.3 | Installation through `VZMacOSInstaller`, `--ecid`, `--identity-from` for Tart, VirtualBuddy and our own format | `ViyImageBuilder/{Installer,Identity,Import}.swift` | Samples of identity files; `isSupported` is checked before the download |
| 6.4 | Recipe engine: screen, dialog, action, wait, stop | `ViyImageBuilder/Recipe.swift` | A button of the same name under a dialog is not pressed; a loop and an unknown screen stop the engine |
| 6.5 | Recipe for Setup Assistant 13 | `ViyImageBuilder/Resources/setup-13.json` | Every saved screen gives the expected action |
| 6.6 | Stages with an APFS clone, going on after a failure, `--accept-license` | `ViyImageBuilder/Builder.swift` | A failure in every stage, and going on from it |
| 6.7 | Installing the guest tools, settings of the system, the end of Spotlight indexing (otherwise every clone indexes the disk anew), time zone, Accessibility, a check of a clone | `ViyImageBuilder/{GuestSetup,AccessibilitySwitch,Builder}.swift` | A time zone that could not be set gives a warning, not a failure |
| 6.8 | The path for macOS 27 and the Accessibility recipe for it | `ViyImageBuilder/{Builder,AccessibilitySwitch}.swift` | An API that is not available gives a clear error |
| 6.9 | `viy image list, import, delete`; an image is deleted only after a confirmation | `Host/Sources/viy/Image.swift` | Refused while the image is being cloned or built |

Reference: `installer.swift`, `ocr.swift` and `setup-assistant/` of the trial code (not kept). Downloading the IPSW of macOS 27 and accepting its license need the owner's separate permission before 6.1.

**Check of the stage:** `viy image build` makes 13.6 and 27 without human action, with Accessibility and without. The UDID in the guest matches the expected one for 13.6, and for 27 with model v1.

## 11. Readiness criteria and where they are met

| Criterion of the design (section 12) | Where |
|---|---|
| 1. Images of 13.6 and 27 without human action | Stage 6 |
| 2. A clone is ready in 20 seconds | Stage 2, then measured in every run |
| 3. 20 runs in a row in both modes | Stage 5, again after stage 6 on the images built there |
| 4. Claude Code, 9 out of 10 | Stage 5 |
| 5. UDID from a given ECID | Stage 6 |
| 6. Locked host, display asleep | Stage 1, again at the end |
| 7. Credentials | Stage 4 |
| 8. Two VMs with one ECID: v1 yes, v2 no | v1 in stage 1; the refusal for v2 by a test in stage 1, on a real VM in stage 6 |

Each task covers its section of the design in full. If the plan and the design differ, the design holds, and the difference is corrected in both.

## 12. Order and parallel work

The stages go one after another. Inside a stage these pairs are independent: 1.2 and 1.3–1.5; 1.7 and 1.8; 2.5–2.7 and 2.8; 4.1–4.3 and 4.4; 5.2 and 5.3–5.5. After each stage there is a code review, the results of the check are written down in `docs/`, and there is a short demonstration.

## 13. Where we stop and ask

- 2.4 shows that the started process inherits Accessibility: the way commands are started changes.
- 6.1 shows that v2 does not survive a change of the ECID: the fallback from 6.1 of the design applies.
- The main way of reading the screen has stopped working after an update of the host.
- An IPSW has to be downloaded, a license accepted, data deleted, or the real Keychain used.
