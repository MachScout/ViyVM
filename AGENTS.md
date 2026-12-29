# Rules for work on ViyVM

ViyVM runs macOS virtual machines on a Mac with Apple silicon, for testing applications and for AI agents. It is one product of several
parts: an application, a command line with an MCP server, guest tools, and a test library.

These rules are for people and for coding agents alike. `CLAUDE.md` only points here.

## Where things are

| Path | What |
|---|---|
| `Shared/` | The protocol between host and guest |
| `Host/` | Everything that runs on the Mac: core, runner of a VM, network, image builder, MCP, application, `ViyTest` |
| `Guest/` | Guest tools. They have to build for macOS 13 |
| `Python/` | `viytest`, the same as `ViyTest` for pytest. Samples in `Shared/Samples` keep the two alike |
| `Examples/` | Tests written with `ViyTest`, and the small application that they test |
| `scripts/` | Build, sign, check, release |
| `docs/guide/` | For users. Kept up to date with the code |
| `docs/design/`, `docs/plans/`, `docs/results/` | Dated records. Not updated later |
| `.claude/skills/` | How to do recurring work; `.agents/skills` is a link to it |

Names of programs, modules and identifiers: [docs/architecture.md](docs/architecture.md). A name says what the thing does. What runs in
the VM begins with `viy-guest-` or `ViyGuest`; bundle IDs begin with `com.machscout.viyvm`.

## Language

- Everything in the repository is in English: code, comments, messages, documents, skills, commits, branch names.
- Ukrainian is only a translation of the interface of the application, in `Host/Sources/ViyCore/Words.swift`. Write a text of the
  interface in English in the code and add its translation there; a test finds the missing ones.
- Plain words and short sentences. Say what a thing does and what it does not do. No marketing.

## Branches and repositories

- Development is in the private repository `MachScout/ViyVM-private` (`origin`). The public one, `MachScout/ViyVM` (`public`), gets only
  `master` and version tags, when a version is released.
- Work in a branch of its own: `feature/…`, `fix/…`, `docs/…`, `release/…`. Never commit to `master` directly.
- A branch comes to `master` as one squash commit with everything that belongs to the change: code, tests, guides, translations.
- Branches stay in the private repository after that. Don't delete them unless the owner asks.
- Whatever is on `master` becomes public. No names of other projects, no paths or identifiers of a person's Mac, no secrets, no
  pictures with private data. `scripts/check-repo.py` finds the usual ones.
- Agents push, merge to `master`, publish and release only when the owner has asked for it.
- There is no CI on GitHub, by decision of the owner. Don't add workflows without asking.

The subject of a commit says what is different now, in one sentence. The body says why, and what was checked.

## Before a change is done

```bash
scripts/check-repo.py    # language, private data, versions, links; one second
scripts/test.sh          # unit tests; no VM, no user Keychain
scripts/build.sh         # build/ViyVM.app, signed
```

- New behavior has a test. A fault gets a test that fails without the fix.
- What touches the guest, the runner, input or waiting is also checked on real VMs: skill `live-checks`. Unit tests alone prove little
  there.
- Say what was not checked. A result that was not seen is not a result.
- A change that a user can notice changes its guide in `docs/guide/` and a line under *Unreleased* in `CHANGELOG.md`.
- A larger change begins with a short design in `docs/design/YYYY-MM-DD-topic.md`, approved by the owner. What was measured goes to
  `docs/results/`.

## Code

- Swift, no warnings added. Look at the neighbouring code first and write the same way: compact, few layers, no abstraction before
  there are two users of it.
- A comment tells why, or what was observed on which version of macOS. It does not repeat the code.
- Errors are `ViyError` with a message for a person and, where there is a way out, a `hint` that says what to do.
- No fixed pauses where something can be waited for.
- What could not be read from the guest is unknown, never a guess.
- New dependencies need a reason. After any change of them update `THIRD_PARTY_NOTICES.txt`.

## What must never happen

- Values of accounts never get into answers, logs, events, the guest tools or a test report. They go only through the virtual keyboard.
- ViyVM never turns on secure event input itself, neither on the Mac nor in the VM.
- Tests never use the user's Keychain, images or VMs. Live checks only touch VMs named `test-…`.
- No writing into the TCC database, no ready-made images of other projects.
- Don't stop, change or delete VMs, images or accounts that you did not make.
- Don't build into a `build/` from which VMs or an MCP server are running, unless they are yours: use a worktree.

## Skills

| Skill | When |
|---|---|
| `live-checks` | Checking a change on real VMs |
| `guest-tools` | Changing the guest tools and getting them into images |
| `new-macos-version` | Teaching the image builder and `viy grant` a new macOS |
| `release` | Making and publishing a version. Only when the owner asks |
