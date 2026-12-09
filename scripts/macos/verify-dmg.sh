#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
DMG_FILE="$ROOT_DIR/dist/Cluster-0.7.0-arm64.dmg"
REQUIRE_RELEASE="${REQUIRE_RELEASE:-0}"
MOUNT_POINT="$(mktemp -d -t cluster-dmg-mount)"
MOUNTED=0
cleanup() {
  if [[ "$MOUNTED" == "1" ]]; then
    hdiutil detach "$MOUNT_POINT" -quiet || true
  fi
  rmdir "$MOUNT_POINT" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

if [[ ! -f "$DMG_FILE" ]]; then
  echo "DMG not found: $DMG_FILE" >&2
  exit 1
fi

hdiutil verify "$DMG_FILE" >/dev/null
hdiutil attach "$DMG_FILE" -readonly -nobrowse -mountpoint "$MOUNT_POINT" -quiet
MOUNTED=1

APP_BUNDLE="$MOUNT_POINT/Cluster.app"
PLIST="$APP_BUNDLE/Contents/Info.plist"
EXECUTABLE="$APP_BUNDLE/Contents/MacOS/Cluster"
if [[ ! -d "$APP_BUNDLE" || ! -x "$EXECUTABLE" ]]; then
  echo "Cluster.app is missing or incomplete." >&2
  exit 1
fi
if [[ ! -L "$MOUNT_POINT/Applications" ]]; then
  echo "The DMG does not contain an Applications shortcut." >&2
  exit 1
fi

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
BUNDLE_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$PLIST")"
BUNDLE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
[[ "$BUNDLE_ID" == "com.aviral.cluster" ]] || { echo "Unexpected bundle ID: $BUNDLE_ID" >&2; exit 1; }
[[ "$BUNDLE_NAME" == "Cluster" ]] || { echo "Unexpected bundle name: $BUNDLE_NAME" >&2; exit 1; }
[[ "$BUNDLE_VERSION" == "0.7.0" ]] || { echo "Unexpected version: $BUNDLE_VERSION" >&2; exit 1; }
[[ " $(lipo -archs "$EXECUTABLE") " == *" arm64 "* ]] || { echo "Cluster is not arm64." >&2; exit 1; }

if find "$APP_BUNDLE/Contents" \( -name 'Electron Framework.framework' -o -name 'app.asar' -o -path '*/frontend/index.html' \) -print -quit | grep -q .; then
  echo "Web or Electron runtime files were found in the native app." >&2
  exit 1
fi
if ! otool -L "$EXECUTABLE" | grep -q '/SwiftUI.framework/'; then
  echo "Cluster executable is not linked to native SwiftUI." >&2
  exit 1
fi

SMOKE_OUTPUT="$("$EXECUTABLE" --cluster-smoke-test)"
[[ "$SMOKE_OUTPUT" == "Cluster native macOS application 0.7.0" ]] || {
  echo "Native executable smoke test failed: $SMOKE_OUTPUT" >&2
  exit 1
}

TOOL_OUTPUT="$(env PATH='/usr/bin:/bin' "$EXECUTABLE" --cluster-tool-diagnostics)"
if grep -q '=missing' <<<"$TOOL_OUTPUT"; then
  echo "Finder-safe automatic tool discovery failed: $TOOL_OUTPUT" >&2
  exit 1
fi

codesign --verify --deep --strict "$APP_BUNDLE"
SIGNATURE="$(codesign -dvv "$APP_BUNDLE" 2>&1 || true)"
if [[ "$REQUIRE_RELEASE" == "1" ]]; then
  [[ "$SIGNATURE" == *"Authority=Developer ID Application:"* ]] || {
    echo "Release app is not signed with Developer ID Application." >&2
    exit 1
  }
  xcrun stapler validate "$DMG_FILE" >/dev/null
  spctl --assess --type open --context context:primary-signature -vv "$DMG_FILE" >/dev/null
fi

echo "Bundle identifier: $BUNDLE_ID"
echo "Product version: $BUNDLE_VERSION"
echo "Architecture: $(lipo -archs "$EXECUTABLE")"
echo "Runtime: native SwiftUI"
echo "Tool discovery: Finder-safe automatic resolution"
echo "DMG SHA-256: $(shasum -a 256 "$DMG_FILE" | awk '{print $1}')"
echo "DMG verification passed: $DMG_FILE"
