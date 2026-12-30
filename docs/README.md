# Documentation

## Guides

For those who use ViyVM. They describe the current version.

- [Getting started](guide/getting-started.md): install, first image, first VM
- [Images](guide/images.md): building macOS images, hardware model and UDID
- [Registry](guide/registry.md): images on a server of your own, shared by several Macs
- [The application](guide/app.md)
- [Command line](guide/command-line.md): scripts, saved state, recording
- [Agents](guide/agents.md): the MCP server
  - [Rules for agents](guide/policy.md): what they may do, and what you are asked
  - [Journal](guide/journal.md): what was done in VMs, and by whom; [time and tokens](guide/usage.md) of a run
  - [From the work of an agent to a test](guide/make-test.md)
- [UI tests in Swift](guide/ui-tests.md): the library ViyTest; [in Python](guide/python-tests.md): viytest for pytest
  - [One command for all versions of macOS](guide/test-runs.md), with one report, also for CI
  - [Conditions](guide/conditions.md): language, clock, free space, appearance
  - [What changed in the system](guide/system-changes.md): installers and removals
  - [Updates of an application](guide/app-updates.md) from its old versions
  - [Starting from a saved desktop](guide/saved-start.md) instead of booting
- [Running a build of Xcode in a VM](guide/xcode.md): its output, exit code or crash
- [Updates of macOS](guide/updates.md): a newer version or a beta in a VM
- [VMs on other Macs](guide/macs.md): two more places for each Mac you have
- [Network](guide/network.md), [Accounts](guide/accounts.md), [Permissions](guide/permissions.md),
  [Guest tools](guide/guest-tools.md)

## For developers

- [Architecture](architecture.md): programs, modules, names, files
- [Development](development.md): building, checks, branches, releases
- [AGENTS.md](../AGENTS.md): the rules, for people and for coding agents

## Records

Written once, with the date of that day, and not updated afterwards: names and numbers in them may be out of date.

- [design/](design): what was decided and why
- [plans/](plans): how it was going to be built
- [results/](results): what was built, measured and found, with everything that was not checked

| Subject | Design | Results |
|---|---|---|
| First version | [design](design/2026-12-23-first-version.md), [plan](plans/2026-12-23-first-version.md) | [runner](results/runner.md), [guest tools](results/guest-tools.md), [accessibility](results/accessibility.md), [credentials](results/credentials.md), [MCP and files](results/mcp-and-files.md), [image builder](results/image-builder.md) |
| Application | [design](design/2026-12-23-app.md), [settings and machines](design/2026-12-24-app-settings-and-machines.md) | [application](results/app.md), [settings and machines](results/app-settings-and-machines.md) |
| Builds from Xcode | [design](design/2026-12-29-xcode-debug.md) | |
| What agents see | [screen map](design/2026-12-23-screen-map.md), [waiting](design/2026-12-24-input-waits.md) | [screen map](results/screen-map.md), [waiting](results/input-waits.md), [what agents see](results/what-agents-see.md), [commands and pasting](results/commands-and-pasting.md), [command line](results/command-line.md) |
| Network | [design](design/2026-12-23-guest-network.md), [window](design/2026-12-26-network-window.md) | [results](results/guest-network.md), [window](results/network-window.md) |
| Test library | [design](design/2026-12-23-test-library.md) | [results](results/test-library.md), [LuLu](results/lulu.md) |
| macOS 14, 15 and 26 | | [images](results/images.md), [permissions](results/permissions.md) |
| Saved state | | [results](results/saved-state.md) |
| A picture that stands still | | [results](results/frozen-picture.md) |
| CI: registry, runners, jobs | [design](design/2026-12-25-ci.md) | [registry](results/registry.md) |
| Release 0.1.0 | | [what was checked](results/release-0.1.md) |
| Release 0.1.1 | | [what was checked](results/release-0.1.1.md) |
| Tests and more for agents | [plan](plans/2026-12-25-tests-and-agents.md) | [live checks](results/live-checks.md), [updates of an application](results/app-updates.md), [time and tokens](results/usage.md) |
