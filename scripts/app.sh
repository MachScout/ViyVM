#!/bin/bash
# Puts ViyVM.app together from what is in build/ and signs it. Run by build.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
conf=${1:-debug}
host=$(swift build --package-path Host -c "$conf" --show-bin-path)
new=build/.ViyVM.app.new; rm -rf "$new"
app="$new/Contents"; runner="$app/Helpers/ViyVM Runner.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources" "$runner/MacOS" "$runner/Resources"
cp Host/Install/App.plist "$app/Info.plist"; cp Host/Install/Runner.plist "$runner/Info.plist"
cp "$host/ViyVMApp" "$app/MacOS/ViyVM"; [ "$conf" = debug ] || strip -S "$app/MacOS/ViyVM"
cp Host/Install/AppIcon.icns "$app/Resources/"; cp Host/Install/AppIcon.icns "$runner/Resources/"
cp build/viy "$runner/MacOS/viy"; cp build/viy-ocr "$app/Helpers/viy-ocr"
ln -s "ViyVM Runner.app/Contents/MacOS/viy" "$app/Helpers/viy"
cp -R build/guest-tools "$app/Resources/guest-tools"; rm -f "$app/Resources/guest-tools/install.sh"
cp build/ViyGuestTools.img "$app/Resources/"
cp LICENSE THIRD_PARTY_NOTICES.txt "$app/Resources/"
plutil -lint -s "$app/Info.plist" "$runner/Info.plist"
# Inside out. `viy` keeps its identifier: the accounts in the Keychain are open to it by name.
scripts/sign.sh com.machscout.viyvm.runner "$app/Helpers/ViyVM Runner.app" scripts/viy.entitlements
scripts/sign.sh com.machscout.viyvm "$new"
codesign --verify --strict --deep "$new"
# Moved as a whole: programs of running VMs keep their old files.
if [ -d build/ViyVM.app ]; then rm -rf build/.ViyVM.app.old; mv build/ViyVM.app build/.ViyVM.app.old; fi
mv "$new" build/ViyVM.app; rm -rf build/.ViyVM.app.old
