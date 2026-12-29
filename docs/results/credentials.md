# Credentials: results

Stage 4 of the [plan](../plans/2026-12-23-first-version.md). Date: 2026-12-23. Host: macOS 27.4, M1 Pro. Guests: Ventura 13.6 (v1) and macOS 27.3.1 (v2). "With AX" means clones of the `-tools-ax` images, "without AX" clones of `-tools`.

| Check (`viy-e2e credentials`) | 13.6 with AX | 13.6 without AX | 27.3.1 with AX | 27.3.1 without AX |
|---|---|---|---|---|
| Logging in to a test form in Safari: login, password, `submit` | yes | yes | yes | yes |
| A `totp` code, then the login replaces it in the same field | yes | yes | yes | yes |
| A password into an ordinary field → `not_secure_field`, not a single key pressed | yes | yes | yes | yes |
| The page moves the focus after 4 characters → `interrupted` | yes | yes | yes | yes |
| Characters in the wrong field after that | 0 | 0 | 0 | 0 |
| Unlocking the screen of the VM | yes | yes | yes | yes |
| Login screen after logging out (`viy-guest-daemon` answers) | yes | yes | yes | yes |
| The typed login is replaced with `‹site.login›` in the output of `vm_exec` | yes | yes | yes | yes |
| The password in `run.log`, the guest's logs, the answers to clients, the protocol frames to and from the guest | 0 matches | 0 matches | 0 matches | 0 matches |

The page knows only checksums of the values, so it does not pass the values through the guest itself. The accounts for the check were in a temporary file. Only the debug build understands that file, and only it can record frames.

Repeated on the new images: `elements` on both systems, `tools` on 13.6, `input` on 27. Unit tests: Guest 47, Shared 8, Host 28 + 42 + 6. TOTP was compared with the examples of RFC 6238.

`viy credentials set, list, import, remove` were checked in a pseudo-terminal: the password is not shown, and errors name the field, not the value.

The real Keychain was checked once with the owner's permission, on the item `viy-check`: adding it, listing, changing it from the CLI, reading it from the runner of a running VM, deleting it. Each action took less than a second, with no refusals and no timeouts. The item was deleted; no others were touched.

## Findings

- **ViyVM never switches secure input on.** The password field itself does that; we only read the state.
- A password field does not switch secure input on right after it gets the focus. The runner waits up to 1.5 s and then refuses.
- Once, on 13.6, the login arrived without its first letter. The page's counter showed that the letter had arrived, but a late "select all" let the next letter replace it. After Cmd+A there is now a pause of 250 ms. The fault could not be reproduced on purpose: 0 losses in 81 repetitions without the pause and 0 in 81 with it. So the cause is inferred from the counter, not from a comparison.
- On the login screen of macOS 27 secure input is switched on before the field accepts keys. Without a pause the first login after the start of the VM failed (one of six in a row); with a pause of 2 s there were no failures.
- Safari shows a small autofill window of its own under the field. Without Accessibility it looked like a change of focus, so windows inside another window of the same application are not counted.
- macOS 27 sometimes does not show the menu bar after the login until there is a click on the desktop.

## Limits

- Without Accessibility a move between two password fields in one window goes unnoticed.
- `typed` means that the keys were pressed, not that the site accepted the value.
- The guest's keyboard layout has to be US.
- The login and the email address can be seen in screenshots.

**Not checked:** `--allow-visible` on a real VM, only in tests; the login screen before the first login after a start, because the images log in automatically.
