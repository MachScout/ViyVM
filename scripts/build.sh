#!/bin/bash
# Builds and signs everything into build/. Usage: scripts/build.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."
conf=${1:-debug}
swift build --package-path Host -c "$conf"
swift build --package-path Guest -c "$conf"
mkdir -p build
host=$(swift build --package-path Host -c "$conf" --show-bin-path)
guest=$(swift build --package-path Guest -c "$conf" --show-bin-path)
# Copy to a new file: replacing a signed binary in place makes the kernel kill it. A release goes without the debugging symbols, which
# hold the paths of this Mac; the names of functions stay, for reports about crashes.
put() { rm -f "build/$2"; cp "$1/$2" "build/$2"; [ "$conf" = debug ] || strip -S "build/$2"; }
put "$host" viy; put "$host" viy-e2e; put "$guest" ViyGuestTools; put "$guest" viy-guest-daemon
# viy-ocr is replaced only when its code changed: the system prepares its recognition model anew for every new program.
sum="$(shasum -a 256 "$host/viy-ocr" | cut -d' ' -f1)${VIY_TIMESTAMP:+ with a time stamp}"
if [ ! -f build/viy-ocr ] || [ "$(cat build/.viy-ocr.sum 2>/dev/null)" != "$sum" ]; then
  put "$host" viy-ocr; scripts/sign.sh com.machscout.viyvm.ocr build/viy-ocr; echo "$sum" > build/.viy-ocr.sum
fi
scripts/sign.sh com.machscout.viyvm.runner build/viy scripts/viy.entitlements
scripts/sign.sh com.machscout.viyvm.e2e build/viy-e2e
scripts/sign.sh com.machscout.viyvm.guest-tools build/ViyGuestTools
scripts/sign.sh com.machscout.viyvm.guest-daemon build/viy-guest-daemon
scripts/guest-tools.sh
scripts/app.sh "$conf"
echo "built and signed: build/ ($conf)"
