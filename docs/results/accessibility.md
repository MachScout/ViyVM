# Accessibility: results

Stage 3 of the [plan](../plans/2026-12-23-first-version.md). Date: 2026-12-23. Host: macOS 27.4, M1 Pro. Guests: Ventura 13.6 (v1) and macOS 27.3.1 (v2), clones of the `-tools-ax` images.

The scenarios `prepare-tools`, `prepare-ax` and `first-boot` named here are gone: `viy image build` does all of that now.

| Check (`viy-e2e elements`, `viy-e2e browser`) | 13.6 | 27.3.1 |
|---|---|---|
| The Accessibility permission holds in a clone and after new guest tools are installed | yes | yes |
| TextEdit window: 11 elements | 31 ms | 30 ms |
| `set_value` into a text field, the menu item "Save" through `press`, the new text is in the file | yes | yes |
| Events of focus, title, menu and sheet (with its parent window) | yes | yes |
| A hung application: named in `unresponsive`, the rest is read | 0.3 s | 0.3 s |
| An element of a closed application → `stale_ref` | yes | yes |
| Safari: form, `set_value`, button, change of text; the password does not get out | yes | yes |
| Chrome: the same | yes | yes |
| Without the permission → `accessibility_not_granted` (`viy-e2e tools`) | yes | yes |
| The scenario `tools` of [stage 2](guest-tools.md) on the new images | passed | passed |
| The scenarios `input` and `smoke` of [stage 1](runner.md) on the new images | passed | not repeated |

VS Code (Electron) was checked by hand on 13.6: `AXManualAccessibility` is set, and the content of the window can be read.

Chrome and VS Code were copied from this Mac on a temporary disk; nothing was downloaded. The images don't contain them.

## Findings

- **Closed submenus must not be read without need.** Reading makes the application fill them. For "File ▸ Share" the system asks all extensions, and TextEdit on 13.6 hung for 10–18 s. Such items now have the state `submenu`, and their content is read only by `ref`. Even then the application may hang for a few seconds.
- Safari silently drops `set_value` when the field is not in focus. ViyGuestTools then sets the focus and tries again.
- Chrome on 27 answers `AXEnhancedUserInterface` with the error -25208 but switches the tree on. While they are starting, browsers don't accept the flag (-25204); then it is tried again.
- For a process that has ended, AX gives the same error as for one that hangs, so it is checked whether the process is alive.
- A page that is loading sometimes does not answer in time. The request is repeated up to three times, and a part that is lost is marked `no_answer` in `truncated`.
- Text recognition on the full screen misses the red "OK" in the permission sheet of macOS 27. The scenario reads the column of buttons separately. System Settings on 13.6 sometimes opens one level above the list; the scenario then goes into the list by itself.
- `hdiutil create -srcfolder` asks for administrator rights when the files belong to root. An ordinary copy is needed first.

## Differences from the plan

- The logic of walking the tree, references, actions and matching is in `ViyGuestCore/AX`, because the tests see only that module; `ViyGuestTools/AX` keeps the calls to the system.
- The permission is still given by the scenario `viy-e2e prepare-ax`. The recipe `recipes/accessibility-13.json` will come with the image builder.

**Not checked:** tables with many rows, `show_menu` and `scroll_to_visible` on a real VM, other browsers based on Chromium.
