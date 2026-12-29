#!/bin/bash
# Builds, signs, notarizes and packs the version of this checkout: build/release/ViyVM-<version>.zip
# VIY_NOTARY_PROFILE names a profile of notarytool in the Keychain, made once with: xcrun notarytool store-credentials
set -euo pipefail
cd "$(dirname "$0")/.."
profile=${VIY_NOTARY_PROFILE:?name a profile of notarytool}
[ -z "$(git status --porcelain)" ] || { echo "release.sh: there are changes that are not committed" >&2; exit 1; }
scripts/check-repo.py
version=$(plutil -extract CFBundleShortVersionString raw Host/Install/App.plist)
out=build/release; rm -rf "$out"; mkdir -p "$out"
VIY_TIMESTAMP=1 scripts/build.sh release
if LC_ALL=C grep -rlaF "$HOME/" build/ViyVM.app; then echo "release.sh: these files hold paths of this Mac" >&2; exit 1; fi

# Without extended attributes: the plain unzip makes files of them, and with these the signature is not valid.
pack() { ditto -c -k --norsrc --noextattr --noqtn --noacl --keepParent build/ViyVM.app "$1"; }
pack "$out/upload.zip"
xcrun notarytool submit "$out/upload.zip" --keychain-profile "$profile" --wait --output-format json > "$out/notary.json"
id=$(plutil -extract id raw "$out/notary.json") status=$(plutil -extract status raw "$out/notary.json")
if [ "$status" != Accepted ]; then
  echo "release.sh: Apple says $status" >&2
  xcrun notarytool log "$id" --keychain-profile "$profile" >&2; exit 1
fi
xcrun stapler staple -q build/ViyVM.app
xcrun stapler validate -q build/ViyVM.app
spctl --assess --type execute --verbose build/ViyVM.app

rm "$out/upload.zip"
pack "$out/ViyVM-$version.zip"
(cd "$out" && unzip -q "ViyVM-$version.zip" && codesign --verify --strict --deep ViyVM.app && xcrun stapler validate -q ViyVM.app && rm -r ViyVM.app)
(cd "$out" && shasum -a 256 "ViyVM-$version.zip" > "ViyVM-$version.zip.sha256" && cat "ViyVM-$version.zip.sha256")
git rev-parse HEAD > "$out/commit"
echo "ready: $out/ViyVM-$version.zip"
