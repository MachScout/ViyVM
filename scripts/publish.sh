#!/bin/bash
# Publishes the version that release.sh has packed: master and the tag go to the public repository, with a release and the ZIP.
# Without --yes it only checks and tells what it would do.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=MachScout/ViyVM out=build/release
fail() { echo "publish.sh: $*" >&2; exit 1; }
push() { git -c credential.helper= -c credential.helper='!gh auth git-credential' push "$@"; }
version=$(plutil -extract CFBundleShortVersionString raw Host/Install/App.plist)
[ -z "$(git status --porcelain)" ] || fail "there are changes that are not committed"
[ "$(git remote get-url public)" = "https://github.com/$repo.git" ] || fail "the remote public has to be https://github.com/$repo.git"
[ -f "$out/ViyVM-$version.zip" ] || fail "there is no $out/ViyVM-$version.zip: run scripts/release.sh first"
[ "$(cat "$out/commit")" = "$(git rev-parse HEAD)" ] || fail "$out was made from another commit: run scripts/release.sh again"
(cd "$out" && shasum -a 256 -c -s "ViyVM-$version.zip.sha256") || fail "the ZIP has changed since it was made"
git fetch -q origin 2>/dev/null || git -c credential.helper= -c credential.helper='!gh auth git-credential' fetch -q origin
[ "$(git rev-parse origin/master)" = "$(git rev-parse HEAD)" ] || fail "this commit is not master of the private repository: push or pull first"
! gh release view "$version" --repo "$repo" >/dev/null 2>&1 || fail "$repo has a release $version already"
scripts/check-repo.py
# On the page of a release a link needs its whole address.
awk -v v="## $version " 'index($0, v) == 1 {on = 1; next} /^## / {on = 0} on' CHANGELOG.md \
  | sed "s#](docs/#](https://github.com/$repo/blob/$version/docs/#g" > "$out/notes.md"
[ -s "$out/notes.md" ] || fail "CHANGELOG.md has nothing about $version"

echo "To $repo go: master $(git rev-parse --short HEAD), the tag $version, a release with ViyVM-$version.zip and these notes:"
cat "$out/notes.md"
[ "${1:-}" = --yes ] || { echo "Nothing was done. To do it: scripts/publish.sh --yes"; exit 0; }
git rev-parse -q --verify "refs/tags/$version" >/dev/null || git tag -a "$version" -m "ViyVM $version"
[ "$(git rev-parse "$version^{commit}")" = "$(git rev-parse HEAD)" ] || fail "the tag $version is on another commit"
push origin "$version"
push public HEAD:refs/heads/master "$version"
gh release create "$version" --repo "$repo" --verify-tag --title "ViyVM $version" --notes-file "$out/notes.md" "$out/ViyVM-$version.zip" "$out/ViyVM-$version.zip.sha256"
