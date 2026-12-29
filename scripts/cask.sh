#!/bin/bash
# Writes the Homebrew cask of a packed version: scripts/cask.sh [<ZIP of release.sh>] [--check]
# It goes next to the ZIP as viyvm.rb and belongs into Casks/ of the tap. Version, checksum and the oldest macOS come from the ZIP itself.
# --check asks brew style and brew audit, in a tap that exists only for that moment. Nothing is installed or published.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "cask.sh: $*" >&2; exit 1; }
zip="" check=""
for a in "$@"; do if [ "$a" = --check ]; then check=1; else zip=$a; fi; done
[ -n "$zip" ] || zip=build/release/ViyVM-$(plutil -extract CFBundleShortVersionString raw Host/Install/App.plist).zip
[ -f "$zip" ] || fail "there is no $zip: run scripts/release.sh first"

inside() { unzip -p "$zip" ViyVM.app/Contents/Info.plist | plutil -extract "$1" raw - || fail "$zip has no ViyVM.app with $1"; }
version=$(inside CFBundleShortVersionString)
[ "$(basename "$zip")" = "ViyVM-$version.zip" ] || fail "$zip holds the version $version"
[ -n "$(unzip -Z1 "$zip" ViyVM.app/Contents/Helpers/viy)" ] || fail "$zip has no viy where the cask expects it"
oldest=$(inside LSMinimumSystemVersion)
case ${oldest%%.*} in
  15) macos=sequoia ;; 26) macos=tahoe ;; 27) macos=golden_gate ;;
  *) fail "add the name that Homebrew has for macOS $oldest" ;;
esac
sum=$(shasum -a 256 "$zip" | cut -d' ' -f1)

cask=$(dirname "$zip")/viyvm.rb
cat > "$cask" <<END
cask "viyvm" do
  version "$version"
  sha256 "$sum"

  url "https://github.com/MachScout/ViyVM/releases/download/#{version}/ViyVM-#{version}.zip"
  name "ViyVM"
  desc "Runs macOS virtual machines for automated testing and for AI agents"
  homepage "https://github.com/MachScout/ViyVM"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :$macos

  app "ViyVM.app"
  binary "#{appdir}/ViyVM.app/Contents/Helpers/viy"

  uninstall quit: "com.machscout.viyvm"

  # Not the folder with images and VMs, and not settings.json, which knows where that folder is.
  zap trash: [
    "~/Library/Caches/viy-ocr",
    "~/Library/Preferences/com.machscout.viyvm.plist",
    "~/Library/Saved Application State/com.machscout.viyvm.savedState",
  ]

  caveats <<~EOS
    Is this Mac ready? Ask:
      viy doctor

    Images and VMs are not deleted with the application, also not by --zap. They are in the folder that
      viy config home
    prints, usually ~/Library/Application Support/ViyVM. Accounts stay in the Keychain.
  EOS
end
END
echo "$cask: ViyVM $version"

[ -n "$check" ] || exit 0
command -v brew > /dev/null || fail "there is no Homebrew on this Mac"
# As a developer for this one call: otherwise brew audit switches the developer mode on for good.
export HOMEBREW_DEVELOPER=1 HOMEBREW_NO_AUTO_UPDATE=1
# Homebrew loads only casks that are trusted. This one is, in a configuration of its own; the list of the person stays as it is.
XDG_CONFIG_HOME=$(mktemp -d); export XDG_CONFIG_HOME
taps=$(brew --repository)/Library/Taps/viyvm tap=homebrew-check$$
# Takes away only what was put there: single files, and folders that are empty then.
clean() {
  rm -f "$taps/$tap/Casks/viyvm.rb" "$XDG_CONFIG_HOME/homebrew/trust.json" "$XDG_CONFIG_HOME/homebrew/trust.json.lock"
  rmdir "$taps/$tap/Casks" "$taps/$tap" "$taps" "$XDG_CONFIG_HOME/homebrew" "$XDG_CONFIG_HOME" 2> /dev/null || true
}
trap clean EXIT
mkdir -p "$taps/$tap/Casks"; cp "$cask" "$taps/$tap/Casks/viyvm.rb"
brew style "$taps/$tap/Casks/viyvm.rb"
brew trust --cask "viyvm/check$$/viyvm" > /dev/null
brew audit --cask --strict "viyvm/check$$/viyvm"
echo "brew style and brew audit accept it"
