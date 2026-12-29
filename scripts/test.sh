#!/bin/bash
# Unit tests of all packages; no VM and no user Keychain involved.
# Arguments go to swift test, for a part of it; then the tests in Python are left out.
set -euo pipefail
cd "$(dirname "$0")/.."
log=$(mktemp -t viy-tests); support=$(mktemp -d -t viy-support); trap 'rm -rf "$log" "$support"' EXIT
# What a test forgets to name must not lie among the settings of the person.
export VIY_SUPPORT=$support
tests() {
    local p=$1; shift
    swift test --package-path "$p" "$@" 2>&1 | tee "$log"
    # A test process that ends in the middle with code 0 has passed, says swift test. The last line of its tests is missing then.
    [ "$(grep -c 'Test run started' "$log")" = "$(grep -c 'Test run with' "$log")" ] || { echo "Tests of $p ended before all of them had run." >&2; exit 1; }
}
tests Shared "$@"; tests Guest "$@"
if [ $# = 0 ]; then
    # Those of ViyTest open disk images. For half a minute after that Finder and each open panel on this Mac (macOS 27.4) looked at the
    # disks with all processors, and tests of the runner that count the time failed. So they come last.
    tests Host --skip ViyTestTests; tests Host --filter ViyTestTests
else tests Host "$@"; fi
[ $# = 0 ] || exit 0
# With the oldest Python that viytest is for, that of Xcode; VIY_PYTHON names another one. pytest comes from the network once.
venv=Python/.build/venv
[ -x "$venv/bin/pytest" ] || { "${VIY_PYTHON:-/usr/bin/python3}" -m venv "$venv"; "$venv/bin/python" -m pip install --quiet --disable-pip-version-check pytest; }
cd Python && PYTHONDONTWRITEBYTECODE=1 .build/venv/bin/python -m pytest -q -p no:cacheprovider
