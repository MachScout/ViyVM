#!/bin/bash
# Puts the signed guest tools on a read-only disk image: build/ViyGuestTools.img. Run after build.sh, which calls it.
set -euo pipefail
cd "$(dirname "$0")/.."
stage=build/guest-tools
inside="$stage/ViyGuestTools.app/Contents/Resources"
rm -rf "$stage"; mkdir -p "$stage/ViyGuestTools.app/Contents/MacOS" "$inside"
cp Guest/Install/Info.plist "$stage/ViyGuestTools.app/Contents/Info.plist"
cp build/ViyGuestTools "$stage/ViyGuestTools.app/Contents/MacOS/ViyGuestTools"
# Everything that runs as root is inside the application, so its signature covers it.
cp build/viy-guest-daemon Guest/Install/com.machscout.viyvm.guest-tools.plist Guest/Install/com.machscout.viyvm.guest-daemon.plist Guest/Install/install.sh "$inside/"
chmod 755 "$inside/install.sh"
printf '#!/bin/bash\nexec "$(dirname "$0")/ViyGuestTools.app/Contents/Resources/install.sh"\n' > "$stage/install.sh"; chmod 755 "$stage/install.sh"
plutil -lint -s "$inside"/*.plist "$stage/ViyGuestTools.app/Contents/Info.plist"
scripts/sign.sh com.machscout.viyvm.guest-tools "$stage/ViyGuestTools.app"
codesign --verify --strict "$inside/viy-guest-daemon"
rm -f build/ViyGuestTools.cdr build/ViyGuestTools.img
# UDTO is a plain raw image, which the virtual machine can attach.
hdiutil create -quiet -srcfolder "$stage" -volname "ViyVM Guest Tools" -fs HFS+ -layout GPTSPUD -format UDTO -o build/ViyGuestTools
mv build/ViyGuestTools.cdr build/ViyGuestTools.img
