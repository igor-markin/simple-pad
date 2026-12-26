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
# Info.plist already names the icon, so the partial plist is not needed.
xcrun actool Resources/AppIcon.icon --compile "$app/Contents/Resources" --app-icon AppIcon \
    --platform macosx --minimum-deployment-target 27.0 --optimization space \
    --output-partial-info-plist build/icon.plist --errors --warnings >build/icon.log || { cat build/icon.log; exit 1; }
# An ad hoc signature: enough to run on the Mac that built it.
codesign --force --sign - "$app"
echo "$PWD/$app"
