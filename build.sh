#!/bin/bash
# Compila FreeNotch e crea build/FreeNotch.app. Con --install la copia in /Applications e la avvia.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/FreeNotch.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/FreeNotch "$APP/Contents/MacOS/FreeNotch"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Creata $APP"

if [[ "${1:-}" == "--install" ]]; then
    pkill -x FreeNotch || true
    rm -rf /Applications/FreeNotch.app
    cp -R "$APP" /Applications/
    open /Applications/FreeNotch.app
    echo "Installata e avviata /Applications/FreeNotch.app"
fi
