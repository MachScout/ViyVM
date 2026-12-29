# Development

The rules, also for coding agents, are in [AGENTS.md](../AGENTS.md). Names and modules are in [Architecture](architecture.md).

## Build

Needs Xcode 27 on a Mac with Apple silicon.

```bash
scripts/build.sh
```

makes in `build/`: `ViyVM.app` with everything inside, and the same programs one by one (`viy`, `viy-e2e`, the guest tools and their
disk image `ViyGuestTools.img`). `scripts/build.sh release` gives the configuration that is published. Try it:

```bash
build/ViyVM.app/Contents/Helpers/viy list
```

Turn on the check before a push, once for each clone of the repository:

```bash
git config core.hooksPath .githooks
```

## Signing

`scripts/sign.sh` takes the first *Developer ID Application* certificate of the Keychain. Another one is chosen with
`VIY_SIGN_IDENTITY`, by its name or its SHA-1.

`VIY_SIGN_IDENTITY=- scripts/build.sh` builds without a certificate. What needs a signature of a developer does not work then:

- accounts in the Keychain: they are open only to a `viy` that Apple's certificates vouch for. Build images with `--account <file>`;
- `viy tools update`: the guest tools accept only an update of the team that signed them;
- the Accessibility permission of the guest tools: macOS binds it to the signature, so it is lost with every new build of them.

For the same reasons guest tools from your own build do not replace those of a published version, and the other way round: build the
images with the same build that you work with.

## Checks

```bash
scripts/check-repo.py
```

```bash
scripts/test.sh
```

The first one looks at the repository itself: language, private data, versions, links, notices. The second one runs the unit tests of
the three Swift packages and of `Python/`; for those it makes an environment of its own once and gets pytest from the network.
`VIY_PYTHON` names another Python than that of Xcode. Neither starts a VM or touches the Keychain. `scripts/test.sh --filter <name>` runs a
part of the Swift tests.

After a change of how ViyTest looks for elements, or of what it says, the answers for viytest are written anew:
[Shared/Samples/viytest](../Shared/Samples/viytest/README.md).

On real VMs:

```bash
build/viy-e2e <scenario> <image>
```

Which scenario proves what, and how to prepare the images: [the skill `live-checks`](../.claude/skills/live-checks/SKILL.md).

Builds with the `debug` configuration know a few variables that a published version ignores. They keep checks away from the data of
the person:

| Variable | What it does |
|---|---|
| `VIY_SUPPORT` | Folder of `settings.json` instead of Application Support |
| `VIY_PROGRAMS` | Folder with the programs that a VM is started with |
| `VIY_TEST_CREDENTIALS` | A JSON file instead of the Keychain |
| `VIY_TEST_APPROVAL` | The answer instead of Touch ID, only with accounts from such a file |
| `VIY_SSH` | A program instead of `ssh`, for [other Macs](guide/macs.md) without another Mac |
| `VIY_WINDOW_PICTURE`, `VIY_PICK` | The application writes a picture of its window with this VM chosen, for documents |

`VIY_HOME`, the folder with VMs and images, works in every build.

## Branches

`master` is what is released next, and it is public. Work goes on in branches of the private repository `ViyVM-private`: `feature/…`,
`fix/…`, `docs/…`, `release/…`. A branch comes to `master` as one squash commit and stays in the private repository. The public
repository gets `master` and version tags together with a release; `.githooks/pre-push` refuses anything else.

## Versions

[Semantic Versioning](https://semver.org), tags without `v`. All parts have the same version: `scripts/set-version.sh 0.1.0` writes it
everywhere, `scripts/check-repo.py` finds a place that was left out.

Steps of a release: [the skill `release`](../.claude/skills/release/SKILL.md). In short: live checks, `CHANGELOG.md`, squash to `master`,
`scripts/release.sh` (builds, signs, notarizes, packs), a try of the packed version, `scripts/publish.sh`.
