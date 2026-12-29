#!/bin/bash
# sign.sh <identifier> <file> [entitlements]: signs with Developer ID.
# VIY_SIGN_IDENTITY overrides the identity; "-" gives an ad-hoc signature (no Keychain access in viy).
set -euo pipefail
id=${VIY_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/{print $2; exit}')}
[ -n "$id" ] || { echo "sign.sh: no Developer ID Application identity; set VIY_SIGN_IDENTITY" >&2; exit 1; }
args=(--force --sign "$id" --identifier "$1" --options runtime)
if [ "$id" = "-" ] || [ -z "${VIY_TIMESTAMP:-}" ]; then args+=(--timestamp=none); else args+=(--timestamp); fi
[ $# -gt 2 ] && args+=(--entitlements "$3")
codesign "${args[@]}" "$2" 2>&1 | grep -v "replacing existing signature" || true
codesign --verify --strict "$2"
