#!/bin/bash
# set-version.sh 0.1.0: writes the version into all places that have one. scripts/check-repo.py finds a place that was left out.
set -euo pipefail
cd "$(dirname "$0")/.."
v=${1:-}
[[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: scripts/set-version.sh <major.minor.patch>" >&2; exit 2; }
for p in Host/Install/App.plist Host/Install/Runner.plist Guest/Install/Info.plist; do
  plutil -replace CFBundleShortVersionString -string "$v" "$p"
  plutil -replace CFBundleVersion -string "$(($(plutil -extract CFBundleVersion raw "$p") + 1))" "$p"
done
sed -i '' -E "s/(viyVersion = )\"[^\"]+\"/\1\"$v\"/" Host/Sources/ViyCore/VMClient.swift
sed -i '' -E "s/(guestToolsVersion = )\"[^\"]+\"/\1\"$v\"/" Guest/Sources/ViyGuestCore/ViyGuestCore.swift
sed -i '' -E "s/(__version__ = )\"[^\"]+\"/\1\"$v\"/" Python/viytest/_version.py
echo "version $v; now write CHANGELOG.md"
