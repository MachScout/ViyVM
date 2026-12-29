#!/bin/bash
# Builds the application that the examples test: Examples/.build/Probe.app
# With --releases also versions of it for the tests of updates: 1.0, 1.5 and 1.9 in Examples/.build/releases, and 2.0 and 3.0 beside it.
set -euo pipefail
cd "$(dirname "$0")"

# make <application> <version> <build> <more lines of Info.plist> <more arguments of codesign>
make() {
  local app=$1 version=$2 build=$3 more=$4; shift 4
  rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
  cp "$program" "$app/Contents/MacOS/Probe"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>CFBundleIdentifier</key><string>com.machscout.viyvm.probe</string>
	<key>CFBundleName</key><string>Probe</string>
	<key>CFBundleExecutable</key><string>Probe</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$version</string>
	<key>CFBundleVersion</key><string>$build</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>NSDesktopFolderUsageDescription</key><string>Shows how a test answers this question.</string>$more
</dict></plist>
PLIST
  codesign -s - -f "$@" "$app" 2>/dev/null
}

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
program=$work/Probe
xcrun swiftc -swift-version 5 -target arm64-apple-macos13.0 Probe/main.swift -o "$program"
make .build/Probe.app 1.0 1 ""
echo "built .build/Probe.app"
[ "${1:-}" = --releases ] || exit 0

# Without a certificate macOS knows one build only. A requirement that all of these meet stands for the certificate of a real application.
known='-r=designated => identifier "com.machscout.viyvm.probe"'
rm -rf .build/releases .build/new; mkdir -p .build/releases .build/new
make "$work/1.0/Probe.app" 1.0 10 "" "$known"; ditto -c -k --keepParent "$work/1.0/Probe.app" .build/releases/Probe-1.0.zip
make "$work/1.5/Probe.app" 1.5 15 "" "$known"; hdiutil create -quiet -fs HFS+ -volname Probe -srcfolder "$work/1.5" .build/releases/Probe-1.5.dmg
make "$work/1.9/Probe.app" 1.9 19 "" "$known"; pkgbuild --quiet --component "$work/1.9/Probe.app" --install-location /Applications .build/releases/Probe-1.9.pkg
make .build/new/Probe.app 2.0 20 "" "$known"; pkgbuild --quiet --component .build/new/Probe.app --install-location /Applications .build/new/Probe-2.0.pkg
# One that does it wrong: macOS does not know it again, because its signature names another identifier, and it forgets a setting.
make .build/new/bad/Probe.app 3.0 30 "<key>ProbeForgets</key><true/>" -i com.machscout.viyvm.probe.bad
echo "built .build/releases and .build/new"
