#!/bin/bash
# Builds out/alplay.app. With --dmg also out/alplay_<version>_aarch64.dmg.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64
app=out/alplay.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
bin=$(swift build -c release --arch arm64 --show-bin-path)
cp "$bin/alplay" "$app/Contents/MacOS/alplay"
install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/alplay"
# mpv and FFmpeg come for both kinds of Mac; half of them is enough.
for framework in "$bin"/*.framework; do
  name=$(basename "$framework" .framework)
  cp -R "$framework" "$app/Contents/Frameworks/"
  binary="$app/Contents/Frameworks/$name.framework/Versions/A/$name"
  [[ $(lipo -archs "$binary") == arm64 ]] || lipo "$binary" -thin arm64 -output "$binary"
  rm -rf "$app/Contents/Frameworks/$name.framework/Headers" "$app/Contents/Frameworks/$name.framework/Modules" \
    "$app/Contents/Frameworks/$name.framework/Versions/A/Headers" "$app/Contents/Frameworks/$name.framework/Versions/A/Modules"
  codesign --force --sign - "$app/Contents/Frameworks/$name.framework"
done
cp Resources/Info.plist "$app/Contents/Info.plist"
[[ out/icon.icns -nt Resources/icon.svg ]] || swift scripts/icon.swift out/icon.icns
cp out/icon.icns "$app/Contents/Resources/icon.icns"
cp -R Resources/en.lproj Resources/tr.lproj Resources/Licences "$app/Contents/Resources/"
codesign --force --options runtime --entitlements Resources/alplay.entitlements --sign - "$app"
echo "$app"

if [[ "${1:-}" == "--dmg" ]]; then
  version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
  dmg="out/alplay_${version}_aarch64.dmg"
  stage=$(mktemp -d)
  trap 'rm -rf "$stage"' EXIT
  cp -R "$app" "$stage/"
  ln -s /Applications "$stage/Applications"
  hdiutil create -quiet -ov -volname alplay -srcfolder "$stage" -format UDZO "$dmg"
  echo "$dmg"
fi
