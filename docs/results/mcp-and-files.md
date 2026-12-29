# MCP and files: results

Stage 5 of the [plan](../plans/2026-12-23-first-version.md). Date: 2026-12-23. Host: macOS 27.4, M1 Pro. Guests: Ventura 13.6 and macOS 27.3.1, **both on model v1 with one ECID**.

## macOS 27 on the old model

The owner pointed out that 27 has to be created with the old architecture. Installing from the same IPSW on model v1, with the ECID of Ventura, took 5 min 45 s. The account was created at the first start without Setup Assistant; the guest tools and Accessibility went in the same way as on v2.

| What | Result |
|---|---|
| `Provisioning UDID` in the 27.3.1 guest | `0000FE00-0123456789ABCDEF`, the same as in Ventura |
| Ventura and macOS 27 with one ECID at the same time | work |

One UDID in the provisioning profile is enough. Images: `macos-27.3.1-v1-clean`, `-base`, `-tools`, `-tools-ax`.

## An agent and a script

The task: open TextEdit, type a sentence, save it through the save panel, close, check the file.

| | 13.6 without AX | 27.3.1 without AX | 13.6 with AX | 27.3.1 with AX |
|---|---|---|---|---|
| Claude Code through MCP (Sonnet) | 5 of 5 | 5 of 5 | 5 of 5 | 5 of 5 |
| `viy-e2e textedit … 20`, in a row¹ | 20 of 20 | 20 of 20 | 20 of 20 | 20 of 20 |

¹ These runs were made before the first click on 27 was fixed; after the fix the scenario was repeated on 27 only once (with AX), successfully.

A separate program checked the file each time, not the agent itself. In the mode with Accessibility the agent had no screenshots, so it worked with elements. A typical run: 15–22 s, 6–11 calls. In the longest one (75 s, 27 calls) the model wrote `~/report11` into the name field, saw this and corrected it. In this check the agent could not use credentials, and could not start, stop or delete VMs.

## The rest (`viy-e2e work`, images with AX and without, both systems)

| Check | Result |
|---|---|
| `vm_exec`: as the user, in the user's session; 1 MiB from each output; a timeout ends the child processes too | yes |
| `vm_copy`: 64 MiB there and back, the checksums match, the files belong to the user | up to 1 s each way |
| An application passes `codesign --verify --strict` after copying | yes |
| No space; an existing file; a folder that can't be accessed | the reason is in the error, nothing is left behind |
| `vm_wait_for`: window, text, element, application, an event between the action and the wait | yes |
| A title or an element without Accessibility | `accessibility_not_granted` at once |
| `viy tools update`: a changed package, somebody else's signature, not an application | refused, nothing changed |
| `viy tools update`: our own package | about 1 s, the Accessibility permission stayed |
| MCP: stdin closed right after the requests | all answers received |
| MCP: a long wait does not hold up other calls | an answer in 0.1 s |
| README: `viy config home`, `claude mcp add`, `claude mcp get` | `Connected` |

The earlier scenarios were repeated with the code of stage 5 and the new images: `tools` and `credentials` (with AX and without), `elements` (with AX), `input` (without AX).

| Scenarios | 13.6 | 27.3.1 |
|---|---|---|
| `tools`, `elements`, `credentials`, `input`, `work` | 7 runs of 7 | 7 runs of 7 |

## The criterion that is not met on 27

| From `viy start` to `guest_ready` | 13.6 | 27.3.1 |
|---|---|---|
| The design requires at most 20 s | 13.9–14.3 s when two VMs are starting | **28–29 s for one VM** |

In [stage 2](guest-tools.md) it was 17–20 s on 27, but at that time the state came too early: the part in the user's session had already connected, while a window of `loginwindow` covered the screen for about 8 s more, and input got lost. Now the runner waits for the end of the login. For 27 the scenario `tools` has a limit of its own, 40 s.

## Findings

- The MCP SDK 1.0.0 loses answers when stdin closes before they are sent. Our transport holds back the end of the input while there are unanswered requests.
- On macOS `shutdown()` does not wake the other side when it is stuck in a write; only `close()` does. Without that a copy hung when the receiver refused in the middle of a large file.
- "The application is running" came true while the keyboard still belonged to Finder. Now only applications that have finished launching count, and there is a condition `active`.
- On macOS 27 the menu bar has no windows of its own, so it can be seen only by text recognition. The runner itself now makes the click after the login, before the state `guest_ready`, and only when the login has ended: before, the click landed in the window of `loginwindow` and was repeated for up to 12 s.
- Two VMs with macOS 27 at the same time, or a build next to the tests, overload the host, and scenarios then run out of time although nothing is wrong.
- When a command or a copy reads Desktop, Documents or Downloads for the first time, a request for permission appears on the screen of the VM, and the command waits for the answer. The descriptions of the tools warn about this.
- The programs of macOS itself don't pass the strict signature check outside their own place, so they are no good for checking a copy.

## Limits

- `vm_exec` through MCP shows up to 30,000 characters of each output, with a gap in the middle; the CLI gives the full output (up to 1 MiB).
- An open pop-up menu can't be read by the identifier of its window; the elements are inside the button that opened it.
- A command that has detached itself from its parent is not ended by the timeout.

**Not checked:** a connection that breaks in the middle of a copy on a real VM (the unit tests cover it); MCP clients other than Claude Code; model v2 with the code of stage 5.
