#!/bin/bash
# Installs or replaces the ViyVM guest tools in this virtual machine. Run with sudo.
set -euo pipefail
# On a real Mac they would only be a door: a daemon with the rights of root that waits for commands from a host.
[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" = 1 ] || { echo "This is not a virtual machine. The ViyVM guest tools are only for VMs; nothing was installed." >&2; exit 1; }
[ "$(id -u)" = 0 ] || { echo "Run: sudo \"$0\"" >&2; exit 1; }
# This script is in the application's Resources, next to the daemon and the job files.
src=$(cd "$(dirname "$0")" && pwd)
app=$(cd "$src/../.." && pwd)
uid=$(stat -f %u /dev/console)

launchctl bootout system/com.machscout.viyvm.guest-daemon 2>/dev/null || true
[ "$uid" -lt 500 ] || launchctl bootout "gui/$uid/com.machscout.viyvm.guest-tools" 2>/dev/null || true

# Made whole where only root can write. In /Applications users can too, and what one of them puts there meanwhile must not become root's.
new=$(mktemp -d /var/db/viy-guest-tools.XXXXXX)
trap 'rm -rf "$new"' EXIT
ditto "$app" "$new/ViyGuestTools.app"
chown -R root:wheel "$new/ViyGuestTools.app"
made=$(stat -f %i "$new/ViyGuestTools.app")
# The daemon runs from the Resources of a second copy. There macOS counts Full Disk Access of the application for it and for the commands it starts,
# and Accessibility not; in Contents/MacOS it would count both, and outside of the application neither. Seen on 27.3.1. It goes by the
# identifier and the signature, so it does not matter that a person gives it to the copy in /Applications. That one is no place for what
# runs as root: users can't change it, but they can rename it and put another one there.
mkdir -p /usr/local/libexec
rm -rf /usr/local/libexec/ViyGuestTools.app /usr/local/libexec/viy-guest-daemon
cp -Rpc "$new/ViyGuestTools.app" /usr/local/libexec/ViyGuestTools.app
# For hosts and scripts that know its earlier place.
ln -s ViyGuestTools.app/Contents/Resources/viy-guest-daemon /usr/local/libexec/viy-guest-daemon
rm -rf /Applications/ViyGuestTools.app
mv "$new/ViyGuestTools.app" /Applications/ViyGuestTools.app
# With a folder of this name there again, mv has put it inside of that one.
[ "$(stat -f %i /Applications/ViyGuestTools.app)" = "$made" ] || { echo "Something else has taken the place of /Applications/ViyGuestTools.app" >&2; exit 1; }
install -o root -g wheel -m 644 "$src/com.machscout.viyvm.guest-daemon.plist" /Library/LaunchDaemons/com.machscout.viyvm.guest-daemon.plist
install -o root -g wheel -m 644 "$src/com.machscout.viyvm.guest-tools.plist" /Library/LaunchAgents/com.machscout.viyvm.guest-tools.plist

# The old job may take a moment to leave.
load() { for _ in 1 2 3 4 5 6 7 8 9 10; do launchctl bootstrap "$1" "$2" 2>/dev/null && return 0; sleep 0.5; done; launchctl bootstrap "$1" "$2"; }
load system /Library/LaunchDaemons/com.machscout.viyvm.guest-daemon.plist
[ "$uid" -lt 500 ] || load "gui/$uid" /Library/LaunchAgents/com.machscout.viyvm.guest-tools.plist
echo "ViyVM guest tools installed"
