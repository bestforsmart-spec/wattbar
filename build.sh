#!/bin/zsh
# Builds WattBar.app and installs it into ~/Applications.
#   ./build.sh            build + install + launch
#   ./build.sh --no-run   build + install only
set -euo pipefail
cd "${0:A:h}"

[[ -f Resources/AppIcon.icns ]] || { print -u2 'Missing Resources/AppIcon.icns'; exit 1; }
swift build -c release --arch arm64

app=build/WattBar.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/arm64-apple-macosx/release/WattBar "$app/Contents/MacOS/WattBar"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"

dest="$HOME/Applications/WattBar.app"
pkill -x WattBar 2>/dev/null || true
rm -rf "$dest"
ditto "$app" "$dest"
echo "Installed: $dest"

[[ "${1:-}" == "--no-run" ]] || open "$dest"
