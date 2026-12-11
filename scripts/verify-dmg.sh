#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${KUBERDEV_OUT_DIR:-${CLUSTER_OUT_DIR:-$ROOT_DIR/dist/macos}}"
EXPECTED_VERSION="$(sed -n 's/^    \.version = "\(.*\)",$/\1/p' "$ROOT_DIR/build.zig.zon")"
DMG_FILE="$OUT_DIR/Kuberdev-$EXPECTED_VERSION.dmg"
REQUIRE_RELEASE="${REQUIRE_RELEASE:-0}"
MOUNT_POINT="$(mktemp -d -t kuberdev-zig-dmg-mount)"
MOUNTED=0
cleanup() {
  if [[ "$MOUNTED" == "1" ]]; then hdiutil detach "$MOUNT_POINT" -quiet || true; fi
  rmdir "$MOUNT_POINT" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

[[ -f "$DMG_FILE" ]] || { echo "DMG not found: $DMG_FILE" >&2; exit 1; }
hdiutil verify "$DMG_FILE" >/dev/null
hdiutil attach "$DMG_FILE" -readonly -nobrowse -mountpoint "$MOUNT_POINT" -quiet
MOUNTED=1

APP="$MOUNT_POINT/Kuberdev.app"
PLIST="$APP/Contents/Info.plist"
EXECUTABLE="$APP/Contents/MacOS/Kuberdev"
GHOSTTY="$APP/Contents/MacOS/libghostty-vt.dylib"
[[ -d "$APP" && -x "$EXECUTABLE" && -f "$GHOSTTY" ]] || { echo "Kuberdev.app is incomplete." >&2; exit 1; }
[[ -L "$MOUNT_POINT/Applications" ]] || { echo "Applications shortcut is missing." >&2; exit 1; }

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
BUNDLE_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$PLIST")"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
[[ "$BUNDLE_ID" == "com.aviral.kuberdev" ]] || { echo "Unexpected bundle ID: $BUNDLE_ID" >&2; exit 1; }
[[ "$BUNDLE_NAME" == "Kuberdev" ]] || { echo "Unexpected bundle name: $BUNDLE_NAME" >&2; exit 1; }
[[ "$VERSION" == "$EXPECTED_VERSION" ]] || { echo "Unexpected version: $VERSION" >&2; exit 1; }
for arch in arm64 x86_64; do
  [[ " $(lipo -archs "$EXECUTABLE") " == *" $arch "* ]] || { echo "Kuberdev has no $arch code." >&2; exit 1; }
  [[ " $(lipo -archs "$GHOSTTY") " == *" $arch "* ]] || { echo "Ghostty runtime has no $arch code." >&2; exit 1; }
done
codesign --verify --strict "$GHOSTTY"

if find "$APP/Contents" -type f \( -name '*.swift' -o -name '*.js' -o -name '*.jsx' -o -name '*.ts' -o -name '*.tsx' -o -name '*.html' -o -name 'app.asar' \) -print -quit | grep -q .; then
  echo "Forbidden Swift or web source/runtime files were found." >&2
  exit 1
fi
if otool -L "$EXECUTABLE" | grep -Eq '/(WebKit|JavaScriptCore|SwiftUI)\.framework/'; then
  echo "Forbidden WebKit, JavaScriptCore, or SwiftUI linkage was found." >&2
  exit 1
fi
otool -L "$EXECUTABLE" | grep -q '/AppKit.framework/'
otool -L "$EXECUTABLE" | grep -q '/Metal.framework/'

SMOKE_OUTPUT="$("$EXECUTABLE" --kuberdev-smoke-test)"
[[ "$SMOKE_OUTPUT" == "Kuberdev native Zig macOS application $EXPECTED_VERSION" ]] || { echo "Native smoke test failed: $SMOKE_OUTPUT" >&2; exit 1; }
# With Finder's short PATH the app must still find each tool this machine has.
# A build machine without kubectl or aws (CI) has nothing to find.
TOOL_OUTPUT="$(env PATH='/usr/bin:/bin' "$EXECUTABLE" --kuberdev-tool-diagnostics || true)"
for tool in kubectl aws; do
  if command -v "$tool" >/dev/null && grep -q "^$tool=missing" <<<"$TOOL_OUTPUT"; then
    echo "Finder-safe tool discovery failed: $TOOL_OUTPUT" >&2
    exit 1
  fi
done
codesign --verify --deep --strict "$APP"
SIGNATURE="$(codesign -dvv "$APP" 2>&1 || true)"
if [[ "$REQUIRE_RELEASE" == "1" ]]; then
  [[ "$SIGNATURE" == *"Authority=Developer ID Application:"* ]] || { echo "Release app lacks Developer ID signature." >&2; exit 1; }
  xcrun stapler validate "$DMG_FILE" >/dev/null
  spctl --assess --type open --context context:primary-signature -vv "$DMG_FILE" >/dev/null
fi

echo "Bundle identifier: $BUNDLE_ID"
echo "Product version: $VERSION"
echo "Architecture: $(lipo -archs "$EXECUTABLE")"
echo "Runtime: Zig + AppKit + Metal + libghostty-vt"
echo "WebKit/SwiftUI: absent"
echo "DMG SHA-256: $(shasum -a 256 "$DMG_FILE" | awk '{print $1}')"
echo "DMG verification passed: $DMG_FILE"
