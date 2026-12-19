#!/bin/bash
# "Kuberdev Dev.app": a quick build for this Mac's CPU only, with its own name and bundle id so it
# opens beside the installed Kuberdev. For trying a change; releases come from build-app.sh.
#
#   ./scripts/build-dev-app.sh            builds dist/dev/Kuberdev Dev.app
#   open -n --env KUBERDEV_STYLE=/path/to/style.conf "dist/dev/Kuberdev Dev.app"
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${KUBERDEV_OUT_DIR:-$ROOT_DIR/dist/dev}"
APP_DIR="$OUT_DIR/Kuberdev Dev.app"
VERSION="$(sed -n 's/^    \.version = "\(.*\)",$/\1/p' "$ROOT_DIR/build.zig.zon")"
TEMP_DIR="$(mktemp -d -t kuberdev-dev-app)"
trap 'rm -rf "$TEMP_DIR"' EXIT INT TERM

[[ "$(uname -s)" == "Darwin" ]] || { echo "Kuberdev Dev.app must be built on macOS." >&2; exit 1; }
cd "$ROOT_DIR"
zig build -Doptimize=ReleaseSafe --prefix "$TEMP_DIR/out"

STAGED="$TEMP_DIR/Kuberdev Dev.app"
mkdir -p "$STAGED/Contents/MacOS" "$STAGED/Contents/Resources"
ditto "$TEMP_DIR/out/bin/Kuberdev" "$STAGED/Contents/MacOS/Kuberdev"
ditto "$TEMP_DIR/out/bin/libghostty-vt.dylib" "$STAGED/Contents/MacOS/libghostty-vt.dylib"

ICONSET="$TEMP_DIR/Kuberdev.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$ROOT_DIR/resources/icon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$ROOT_DIR/resources/icon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$STAGED/Contents/Resources/Kuberdev.icns"

cat > "$STAGED/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>Kuberdev Dev</string>
  <key>CFBundleExecutable</key><string>Kuberdev</string>
  <key>CFBundleIconFile</key><string>Kuberdev.icns</string>
  <key>CFBundleIdentifier</key><string>com.aviral.kuberdev.dev</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Kuberdev Dev</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
plutil -lint "$STAGED/Contents/Info.plist" >/dev/null
codesign --force --sign - "$STAGED/Contents/MacOS/libghostty-vt.dylib"
codesign --force --sign - "$STAGED"

mkdir -p "$OUT_DIR"
rm -rf "$APP_DIR"
mv "$STAGED" "$APP_DIR"
echo "Built: $APP_DIR"
