#!/bin/bash
# Baut Transkripter.app nach build/. Braucht nur die Xcode Command Line Tools.
#   Scripts/build.sh            bauen
#   Scripts/build.sh --install  bauen, nach ~/Applications kopieren und starten
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP="build/Transkripter.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Transkripter" "$APP/Contents/MacOS/Transkripter"
cp Support/Info.plist "$APP/Contents/Info.plist"
if [ -f Support/AppIcon.icns ]; then
    cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
codesign --force --sign - "$APP" >/dev/null 2>&1
echo "Fertig: $APP"

if [ "${1:-}" = "--install" ]; then
    mkdir -p "$HOME/Applications"
    pkill -x Transkripter 2>/dev/null || true
    rm -rf "$HOME/Applications/Transkripter.app"
    cp -R "$APP" "$HOME/Applications/Transkripter.app"
    open "$HOME/Applications/Transkripter.app"
    echo "Installiert und gestartet: ~/Applications/Transkripter.app"
fi
