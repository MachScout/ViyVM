# The command line for agents: results

Date: 2026-12-24. Host: macOS 27.4, M1 Pro. How to use it: [the guide](../guide/command-line.md) and `viy --help`.

The reason: in one run on another project an agent made 314 shell calls with `viy`. It cut 242 of them with `tail` or
`head` and so often lost the reason of an error, wrote helpers of `grep`, `head` and `sed` around `viy elements`, paused with
`sleep` 549 times and never used `viy wait`. The MCP server was connected to other projects only.

## What changed

| | Before | Now |
|---|---|---|
| Errors | The reason, then the hint on a line of its own | Lists first, then one last line with the reason and the hint. The same for words that can't be read; the exit codes 1 and 64 stay |
| `viy input` | `click` by name or coordinates | `click`, `double`, `right`, `move` also by `--role`, `--name`, `--id`, `--value`, `--scope`, `--ref` |
| `viy act` | Only by ref | Also by the same options. Waits up to 5 s until the element is there; several that fit are listed and nothing is done |
| `viy elements` | Everything | `--role`, `--name`, `--id`, `--value` filter; `--limit` then counts those that fit |
| MCP | `claude mcp add viy`, one project | `claude mcp add --scope user viy`, all projects: [the guide](../guide/agents.md), settings of ViyVM.app, `viy mcp --help` |
| `viy --help` | A list of commands | Also: no `sleep`, no list before a click, several actions in one call |
| Unit tests | By hand | By hand. A file for GitHub was written and taken out again, see below |

- With `--json` errors are as they were. Old forms of the commands work as before, `viy act <vm> <ref> press` too.
- An answer that nothing fits a filter goes to standard error with exit code 0, so a script does not take it for an element.
- `--value` is what an element has now; the new value of `set_value` is the last word.
- `act` goes through Accessibility and does not need the element to be visible; `input` uses the mouse and does.

## GitHub

**Not used.** On 2026-12-25 the owner chose to go without CI on GitHub, so the file `.github/workflows/tests.yml` was taken out
again. It has never run. What was found for it, the cost among other things:

- Runner `xcode-27` (macOS 27, Apple silicon, 3 cores, 7 GB) with Xcode 27.2, looked up on 2026-12-24. `macos-26` has only Xcode
  26, whose SDK lacks `VZMacGuestProvisioningOptions`.
- Pushes to `master` and pull requests, not for changes of documents only; read rights only; 30 minutes at most; a newer push
  cancels the older run; actions pinned by commit; the sources of the dependencies are cached.
- The first run may show tests that are too strict about time on three busy cores.
- The login of `gh` needs the scope `workflow` to push such a file; without it GitHub refuses the whole push.
- **Cost.** GitHub dropped the factor of ten: a minute of macOS costs $0.062, ten times that of Linux ($0.006), and is taken from
  a monthly sum, $12 with the plans Free and Free for organizations, $18 with Pro and Team. A cold build of `Host` takes 2:10
  here; for a whole run 5 to 10 minutes are a guess, so $0.31 to $0.62 a run and 19 to 38 runs a month for $12.

Skipped where they can't work, with the reason in the output: pictures of the views without a logged-in user, films without an
H.264 encoder, and, as before, live tests without `VIY_LIVE`. The tests of the Keychain never reach it, and nothing in the unit
tests starts a VM or needs a certificate, so those run everywhere.

## Checked

| | Result |
|---|---|
| Unit tests | Host 304, Shared 23, Guest 57 passed. `answersRequestsWhileOneIsSlow` (Guest, not changed here) failed in 2 of 3 runs beside the builds and tests of the other packages: its slow answer of 0.3 s was not the last one. Alone it passed 5 of 5 |
| Filters of `viy elements` on VMs that were already running, 27.3.1 and 13.6, only looking | By role, name, scope, limit, JSON |
| Errors with `tail -1` | Unknown VM, scope, event type, words that can't be read |
| 25 calls on a clone of `macos-27.3.1-v1-tools-ax` with TextEdit, in half a minute | Passed: `click`, `double`, `right`, `move` by role, name and ref; `act` by role and value, in a closed menu, and for a button of a sheet that came a second later; several that fit, none, a failed second action; the old forms |

The first round on the VM found that `click Format --scope menu_bar` was refused; mended, with a test. On 13.6 only the filters were
tried. The title of a menu item that changes with its state, such as "Wrap to Page", is up to date only a moment after the menu
has closed.
