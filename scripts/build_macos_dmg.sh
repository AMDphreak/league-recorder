#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:-0.2.0}"
ARCH="${2:-$(uname -m)}"
case "$ARCH" in
  x86_64|amd64) ARCH="x64" ;;
  arm64|aarch64) ARCH="arm64" ;;
esac

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "--- Building League Recorder release (macOS $ARCH, native Cocoa/CoreGraphics + tgc) ---"
dub build --compiler=ldc2 --build=release

APP_NAME="League Recorder.app"
STAGE_DIR="$ROOT_DIR/dist/macos-stage-$ARCH"
APP_DIR="$STAGE_DIR/$APP_NAME"
rm -rf "$STAGE_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$ROOT_DIR/league-recorder" "$APP_DIR/Contents/MacOS/league-recorder"
chmod +x "$APP_DIR/Contents/MacOS/league-recorder"
cp "$ROOT_DIR/LICENSE" "$APP_DIR/Contents/Resources/LICENSE"

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>league-recorder</string>
  <key>CFBundleIdentifier</key>
  <string>com.amdphreak.league-recorder</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>League Recorder</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key>
  <string>12.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

ln -s /Applications "$STAGE_DIR/Applications"

mkdir -p "$ROOT_DIR/dist"
DMG_PATH="$ROOT_DIR/dist/LeagueRecorder-${VERSION}-macos-${ARCH}.dmg"
rm -f "$DMG_PATH"

echo "--- Creating DMG: $DMG_PATH ---"
hdiutil create \
  -volname "League Recorder ${VERSION}" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

rm -rf "$STAGE_DIR"
echo "--- Done: $DMG_PATH ---"
