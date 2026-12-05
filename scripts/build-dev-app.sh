#!/bin/bash
set -euo pipefail
if [[ "$(uname -s)" != Darwin ]]; then
    echo "This development bundle requires macOS." >&2
    exit 2
fi
if [[ $# -ne 0 ]]; then
    echo "Usage: bash scripts/build-dev-app.sh" >&2
    exit 2
fi
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
# Build only the GUI product and its read-only dependency graph.
swift build --product chargeguard-app >&2
bin="$(swift build --show-bin-path)"
# Never overwrite an existing app, install to /Applications, or use sudo.
# mktemp creates a private, unique output directory inside SwiftPM build data.
out="$(mktemp -d "$root/.build/ChargeGuard-dev.XXXXXX")"
bundle="$out/ChargeGuard.app"
mkdir -p "$bundle/Contents/MacOS"
cp "$root/AppBundle/Info.plist" "$bundle/Contents/Info.plist"
cp "$bin/chargeguard-app" "$bundle/Contents/MacOS/chargeguard-app"
chmod 755 "$bundle/Contents/MacOS/chargeguard-app"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist" >&2
# No signing identity, entitlements, notarization, launch or system changes.
printf '%s\n' "$bundle"
