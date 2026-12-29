#!/bin/bash
# Builds a release and puts Bombilla.app in /Applications.
#
#   scripts/install.sh              build and install
#   scripts/install.sh DIR          install into DIR instead of /Applications
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "error: $1" >&2; exit 1; }

dest="${1:-/Applications}"
[[ "$(uname -m)" == arm64 ]] || fail "Bombilla needs an Apple Silicon Mac"
(( $(sw_vers -productVersion | cut -d. -f1) >= 26 )) || fail "Bombilla needs macOS 26 or later (this is $(sw_vers -productVersion))"
xcrun --find swift >/dev/null 2>&1 || fail "no Swift compiler: run  xcode-select --install  and start again"
swift_version="$(xcrun swift --version 2>/dev/null | sed -n 's/.*Apple Swift version \([0-9]*\.[0-9]*\).*/\1/p' | head -1)"
[[ "$(printf '6.2\n%s\n' "$swift_version" | sort -V | head -1)" == 6.2 ]] \
    || fail "Swift 6.2 or later is needed (this is ${swift_version:-unknown}): install Xcode 26"
[[ -d "$dest" && -w "$dest" ]] || fail "cannot write to $dest"

if [[ "$dest" == /Applications ]] && pgrep -qf '/Applications/Bombilla.app/Contents/MacOS/Bombilla'; then
    fail "Bombilla is running: quit it first (projects are always saved)"
fi

scripts/build-app.sh release
# Copy beside the old app, then swap, so a failed copy never leaves half an app.
new="$dest/.Bombilla.app.new"
rm -rf "$new"
ditto build/Bombilla.app "$new"
rm -rf "$dest/Bombilla.app"
mv "$new" "$dest/Bombilla.app"
tool="$dest/Bombilla.app/Contents/Helpers/bombilla"
"$tool" version >/dev/null || fail "the installed app does not run"

# A short name for the command line, where that needs no password.
for dir in /opt/homebrew/bin /usr/local/bin "$HOME/.local/bin"; do
    if [[ "$dest" == /Applications && -d "$dir" && -w "$dir" && ( ! -e "$dir/bombilla" || -L "$dir/bombilla" ) ]]; then
        ln -sf "$tool" "$dir/bombilla"; echo "command line: $dir/bombilla"; break
    fi
done
echo "installed: $dest/Bombilla.app"
