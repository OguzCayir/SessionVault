#!/bin/bash
# ./build.sh          -> build/Session Vault.app
# ./build.sh install  -> also copies it to /Applications
set -e
cd "$(dirname "$0")"
APP="build/Session Vault.app"
swift build -c release
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/SessionVault "$APP/Contents/MacOS/"
mkdir -p "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/"
cp archive.py cloud.py Resources/AppIcon.icns LICENSE "$APP/Contents/Resources/"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
if [ "$1" == "install" ]; then
    rm -rf "/Applications/Session Vault.app"
    cp -R "$APP" /Applications/
fi
echo done
