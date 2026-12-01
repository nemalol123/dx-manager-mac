#!/usr/bin/env bash
# Builds dist/DX Manager.app and its DMG. No Developer ID signature, no notarization (ad-hoc signature only).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
VERSION="$(cat VERSION)"; ARCH="${ARCH:-arm64}"; APP="$ROOT/dist/DX Manager.app"
ADB="${ADB:-}"; for a in "$ADB" vendor/adb /opt/homebrew/bin/adb "$HOME/Library/Android/sdk/platform-tools/adb"; do [[ -n "$a" && -x "$a" ]] && ADB="$(readlink -f "$a")" && break; done
[[ -x "$ADB" ]] || { echo "adb not found"; exit 1; }
[[ -f Resources/scrcpy-server ]] || scripts/build-server.sh
swift build -c release --arch "$ARCH" --product DXManager
BIN="$(swift build -c release --arch "$ARCH" --show-bin-path)/DXManager"
[[ "$(lipo -archs "$BIN")" == "$ARCH" ]] || { echo "wrong architecture: $(lipo -archs "$BIN")"; exit 1; }
rm -rf dist; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Licenses"
cp "$BIN" "$APP/Contents/MacOS/DXManager"; strip -x "$APP/Contents/MacOS/DXManager"
cp "$ADB" "$APP/Contents/Resources/adb"; chmod 755 "$APP/Contents/Resources/adb"
cp Resources/scrcpy-server "$APP/Contents/Resources/"
cp LICENSE "$APP/Contents/Resources/Licenses/DX-Manager-MIT.txt"; cp server-src/LICENSE.scrcpy "$APP/Contents/Resources/Licenses/scrcpy-Apache-2.0.txt"
cp THIRD_PARTY.md server-src/CHANGES.md "$APP/Contents/Resources/Licenses/"
[[ -f "$(dirname "$ADB")/NOTICE.txt" ]] && cp "$(dirname "$ADB")/NOTICE.txt" "$APP/Contents/Resources/Licenses/adb-NOTICE.txt"
T="$(mktemp -d)"; swift packaging/icon.swift "$T/i.png"; mkdir "$T/AppIcon.iconset"
for s in 16 32 128 256 512; do sips -z $s $s "$T/i.png" --out "$T/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null; d=$((s*2)); sips -z $d $d "$T/i.png" --out "$T/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null; done
iconutil -c icns "$T/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>DX Manager</string><key>CFBundleDisplayName</key><string>DX Manager</string>
<key>CFBundleIdentifier</key><string>local.dxmanager.mac</string><key>CFBundleExecutable</key><string>DXManager</string>
<key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string><key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>14.0</string><key>NSHighResolutionCapable</key><true/><key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>CFBundleDevelopmentRegion</key><string>en</string><key>CFBundleLocalizations</key><array><string>en</string><string>ru</string></array>
<key>NSLocalNetworkUsageDescription</key><string>DX Manager connects to your phone over Wi-Fi.</string><key>NSBonjourServices</key><array><string>_adb-tls-connect._tcp</string><string>_adb-tls-pairing._tcp</string></array>
<key>NSHumanReadableCopyright</key><string>MIT. Based on DX Manager and scrcpy.</string>
</dict></plist>
P
codesign --force --sign - "$APP/Contents/Resources/adb"; codesign --force --sign - "$APP"; codesign --verify --deep --strict "$APP"
mkdir "$T/dmg"; cp -R "$APP" "$T/dmg/"; ln -s /Applications "$T/dmg/Applications"; cp docs/INSTALL.md "$T/dmg/INSTALL.md"
DMG="dist/DX-Manager-$VERSION-macos-$ARCH.dmg"; hdiutil create -quiet -volname "DX Manager" -srcfolder "$T/dmg" -ov -format UDZO "$DMG"; rm -rf "$T"
(cd dist && shasum -a 256 "$(basename "$DMG")" "DX Manager.app/Contents/MacOS/DXManager" "DX Manager.app/Contents/Resources/scrcpy-server" "DX Manager.app/Contents/Resources/adb" | tee SHA256SUMS.txt)
du -sh "$APP" "$DMG"
