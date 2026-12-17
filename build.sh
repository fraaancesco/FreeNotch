#!/bin/bash
# Builds FreeNotch as a universal app (Apple Silicon + Intel).
#   ./build.sh            -> build/FreeNotch.app
#   ./build.sh --install  -> also copies it to /Applications and launches it
#   ./build.sh --dmg      -> also creates build/FreeNotch-<version>.dmg and build/FreeNotch-<version>.zip
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)

echo "==> Building FreeNotch $VERSION (arm64 + x86_64)"
swift build -c release --arch arm64 --arch x86_64

APP="build/FreeNotch.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/apple/Products/Release/FreeNotch "$APP/Contents/MacOS/FreeNotch"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "==> Created $APP"

case "${1:-}" in
--install)
    pkill -x FreeNotch || true
    rm -rf /Applications/FreeNotch.app
    cp -R "$APP" /Applications/
    open /Applications/FreeNotch.app
    echo "==> Installed and launched /Applications/FreeNotch.app"
    ;;
--dmg)
    STAGE=$(mktemp -d)
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    DMG="build/FreeNotch-$VERSION.dmg"
    rm -f "$DMG"
    hdiutil create -volname "FreeNotch" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
    rm -rf "$STAGE"
    ZIP="build/FreeNotch-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    echo "==> Created $DMG and $ZIP"
    ;;
esac
