---
name: release
description: Make and publish a version of ViyVM - live checks, changelog, squash to master, notarized ZIP, tag and release in the public repository. Use only when the owner asks in this conversation for a release or for one of its steps.
disable-model-invocation: true
---

# Release

Publishing can't be taken back: people may have the commit and the ZIP a minute later. The owner says which version, and says yes again
after seeing what goes out.

## 1. Prepare, in a branch `release/<version>`

1. `scripts/set-version.sh <version>`.
2. `CHANGELOG.md`: what stands under *Unreleased* becomes `## <version> — <date>`, with *Highlights* and *Notes*. These are also the
   notes of the release. Write what a user notices, and what is known not to work.
3. `README.md` and the guides say what this version does. New pictures when the window looks different; only made-up data on them.
4. `scripts/check-repo.py`, `scripts/test.sh`.
5. The skill `live-checks`: all scenarios on macOS 13, 14, 15, 26 and 27, with images whose guest tools are of this version, and one whole
   `viy image build`. Results go to `docs/results/`, with everything that was not checked.

## 2. Bring it to master

One squash commit; the branch stays:

```bash
git switch master && git merge --squash release/<version> && git commit
```

```bash
git push origin master release/<version>
```

## 3. Pack

```bash
VIY_NOTARY_PROFILE=<profile> scripts/release.sh
```

It refuses changes that are not committed. It takes some minutes, most of them at Apple. Then try the ZIP itself, not `build/`:

1. Unpack it into a new folder, `spctl --assess --type execute --verbose` on the application.
2. `viy --version`, `viy mcp` answers, a clone of an image starts, `viy exec`, `viy screenshot`, `viy stop`.
3. Open `ViyVM.app`.

## 4. Publish

Once for each clone: `git remote add public https://github.com/MachScout/ViyVM.git` and `git config core.hooksPath .githooks`.

```bash
scripts/publish.sh
```

only tells what would go out. Show that to the owner and wait for a yes, then the same with `--yes`. Afterwards look at the release as a
stranger does, without being signed in: the page, the ZIP and its checksum, the pictures and links of the README.

## 5. Homebrew

```bash
scripts/cask.sh --check
```

writes `build/release/viyvm.rb` from the ZIP that was published, and asks `brew style` and `brew audit`. Do it only when the release can
be downloaded without being signed in: the cask holds the address and the checksum of the ZIP. The file goes into the repository of the
tap, `MachScout/homebrew-tap`, as `Casks/viyvm.rb`. That is publishing too: show it to the owner and wait for a yes. Then, on a Mac
without ViyVM: `brew install --cask machscout/tap/viyvm`, `viy doctor`.

The tap has to be there from the day on which a version is published whose `docs/guide/getting-started.md` tells about Homebrew. If the
owner does not want it yet, take those lines out before step 1.

## If something is wrong

A published tag is never moved. Make the next patch version instead.
