#!/bin/sh
# Builds build/SimplePad.app. Needs Xcode 27; no other dependencies.
set -eu
cd "$(dirname "$0")/.."

swift build -c release --product SimplePad
binary="$(swift build -c release --show-bin-path)/SimplePad"

app=build/SimplePad.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/SimplePad"
strip -x "$app/Contents/MacOS/SimplePad"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp -R Resources/Fonts "$app/Contents/Resources/Fonts"
# Info.plist already names the icon, so the partial plist is not needed. The paths are absolute
# because actool works in a service that may keep the current folder of an earlier build.
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$PWD/$app/Contents/Resources" --app-icon AppIcon \
    --platform macosx --minimum-deployment-target 27.0 --optimization space \
    --output-partial-info-plist "$PWD/build/icon.plist" --errors --warnings >build/icon.log || { cat build/icon.log; exit 1; }
# An ad hoc signature: enough to run on the Mac that built it.
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$PWD/$app"
