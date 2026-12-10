#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${KUBERDEV_OUT_DIR:-${CLUSTER_OUT_DIR:-$ROOT_DIR/dist/macos-aarch64}}"
APP_DIR="$OUT_DIR/Kuberdev.app"
CONTENTS_DIR="$APP_DIR/Contents"
VERSION="0.10.0"
BUILD_NUMBER="12"
# The oldest macOS the app opens on. The bundled terminal library needs 13.0, so that is the floor.
MIN_MACOS="13.0"
EXPECTED_GHOSTTY_SHA="6f385d3221f8c776ba40530db9baf8c71478907897959849896eeb0ddbf16b41"
RELEASE_BUILD="${KUBERDEV_RELEASE:-${CLUSTER_RELEASE:-0}}"
TEMP_DIR="$(mktemp -d -t kuberdev-zig-app)"
cleanup() { rm -rf "$TEMP_DIR"; }
trap cleanup EXIT INT TERM

[[ "$(uname -s)" == "Darwin" ]] || { echo "Kuberdev.app must be built on macOS." >&2; exit 1; }

cd "$ROOT_DIR"
# Symbols stay in the binary so crash stack traces in the session log name the code.
# Without the target, Zig stamps the binary with this machine's own macOS version and older Macs refuse to open it.
zig build -Doptimize=ReleaseFast -Dstrip=false "-Dtarget=aarch64-macos.${MIN_MACOS}"
BINARY="$ROOT_DIR/zig-out/bin/Kuberdev"
GHOSTTY="$ROOT_DIR/resources/libghostty-vt.dylib"
[[ -x "$BINARY" ]] || { echo "Release executable not found: $BINARY" >&2; exit 1; }
[[ -f "$GHOSTTY" ]] || { echo "Ghostty runtime not found: $GHOSTTY" >&2; exit 1; }
ACTUAL_SHA="$(shasum -a 256 "$GHOSTTY" | awk '{print $1}')"
[[ "$ACTUAL_SHA" == "$EXPECTED_GHOSTTY_SHA" ]] || { echo "Ghostty runtime checksum mismatch." >&2; exit 1; }

STAGED_APP="$TEMP_DIR/Kuberdev.app"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"
ditto "$BINARY" "$STAGED_APP/Contents/MacOS/Kuberdev"
ditto "$GHOSTTY" "$STAGED_APP/Contents/MacOS/libghostty-vt.dylib"
chmod 755 "$STAGED_APP/Contents/MacOS/Kuberdev"
chmod 644 "$STAGED_APP/Contents/MacOS/libghostty-vt.dylib"

ICONSET="$TEMP_DIR/Kuberdev.iconset"
mkdir -p "$ICONSET"
sips -z 16 16 "$ROOT_DIR/resources/icon.png" --out "$ICONSET/icon_16x16.png" >/dev/null
sips -z 32 32 "$ROOT_DIR/resources/icon.png" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
sips -z 32 32 "$ROOT_DIR/resources/icon.png" --out "$ICONSET/icon_32x32.png" >/dev/null
sips -z 64 64 "$ROOT_DIR/resources/icon.png" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
sips -z 128 128 "$ROOT_DIR/resources/icon.png" --out "$ICONSET/icon_128x128.png" >/dev/null
sips -z 256 256 "$ROOT_DIR/resources/icon.png" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
sips -z 256 256 "$ROOT_DIR/resources/icon.png" --out "$ICONSET/icon_256x256.png" >/dev/null
sips -z 512 512 "$ROOT_DIR/resources/icon.png" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
sips -z 512 512 "$ROOT_DIR/resources/icon.png" --out "$ICONSET/icon_512x512.png" >/dev/null
cp "$ROOT_DIR/resources/icon.png" "$ICONSET/icon_512x512@2x.png"
iconutil -c icns "$ICONSET" -o "$STAGED_APP/Contents/Resources/Kuberdev.icns"

cat > "$STAGED_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>Kuberdev</string>
  <key>CFBundleExecutable</key><string>Kuberdev</string>
  <key>CFBundleIconFile</key><string>Kuberdev.icns</string>
  <key>CFBundleIdentifier</key><string>com.aviral.kuberdev</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Kuberdev</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Aviral. All rights reserved.</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
PLIST
plutil -lint "$STAGED_APP/Contents/Info.plist" >/dev/null

if [[ "$RELEASE_BUILD" == "1" ]]; then
  IDENTITY="${CSC_NAME:-}"
  if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$({ security find-identity -v -p codesigning 2>/dev/null || true; } | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1)"
  fi
  [[ -n "$IDENTITY" ]] || { echo "A Developer ID Application certificate is required." >&2; exit 1; }
  SIGN_ARGS=(--force --options runtime --timestamp --sign "$IDENTITY")
else
  SIGN_ARGS=(--force --sign -)
fi
codesign "${SIGN_ARGS[@]}" "$STAGED_APP/Contents/MacOS/libghostty-vt.dylib"
codesign "${SIGN_ARGS[@]}" "$STAGED_APP/Contents/MacOS/Kuberdev"
codesign "${SIGN_ARGS[@]}" "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"

[[ " $(lipo -archs "$STAGED_APP/Contents/MacOS/Kuberdev") " == *" arm64 "* ]] || { echo "Kuberdev executable is not arm64." >&2; exit 1; }
BINARY_MIN_MACOS="$(otool -l "$STAGED_APP/Contents/MacOS/Kuberdev" | awk '/LC_BUILD_VERSION/ {found=1} found && $1 == "minos" {print $2; exit}')"
[[ "$BINARY_MIN_MACOS" == "$MIN_MACOS" ]] || { echo "Kuberdev executable needs macOS $BINARY_MIN_MACOS, expected $MIN_MACOS." >&2; exit 1; }
otool -L "$STAGED_APP/Contents/MacOS/Kuberdev" | grep -q '/AppKit.framework/'
otool -L "$STAGED_APP/Contents/MacOS/Kuberdev" | grep -q '/Metal.framework/'
if otool -L "$STAGED_APP/Contents/MacOS/Kuberdev" | grep -Eq '/(WebKit|JavaScriptCore|SwiftUI)\.framework/'; then
  echo "A forbidden web or SwiftUI framework is linked." >&2
  exit 1
fi
SMOKE_OUTPUT="$("$STAGED_APP/Contents/MacOS/Kuberdev" --kuberdev-smoke-test)"
[[ "$SMOKE_OUTPUT" == "Kuberdev native Zig macOS application ${VERSION}" ]] || { echo "Executable smoke test failed: $SMOKE_OUTPUT" >&2; exit 1; }

mkdir -p "$OUT_DIR"
if [[ -e "$APP_DIR" ]]; then mv "$APP_DIR" "$TEMP_DIR/previous.app"; fi
mv "$STAGED_APP" "$APP_DIR"
echo "Built native Zig app: $APP_DIR"
