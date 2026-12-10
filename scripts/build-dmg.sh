#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${KUBERDEV_OUT_DIR:-${CLUSTER_OUT_DIR:-$ROOT_DIR/dist/macos}}"
VERSION="$(sed -n 's/^    \.version = "\(.*\)",$/\1/p' "$ROOT_DIR/build.zig.zon")"
DMG_FILE="$OUT_DIR/Kuberdev-$VERSION.dmg"
RELEASE_BUILD="${KUBERDEV_RELEASE:-${CLUSTER_RELEASE:-0}}"
TEMP_DIR="$(mktemp -d -t kuberdev-zig-dmg)"
cleanup() { rm -rf "$TEMP_DIR"; }
trap cleanup EXIT INT TERM

[[ "$(uname -s)" == "Darwin" ]] || { echo "Kuberdev DMG must be built on macOS." >&2; exit 1; }

if [[ "$RELEASE_BUILD" == "1" ]]; then
  if ! { [[ -n "${APPLE_API_KEY:-}" && -n "${APPLE_API_KEY_ID:-}" && -n "${APPLE_API_ISSUER:-}" ]] || [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]]; }; then
    echo "Apple notarization credentials are required for a release DMG." >&2
    exit 1
  fi
fi

"$SCRIPT_DIR/build-app.sh"
STAGING="$TEMP_DIR/Kuberdev"
mkdir -p "$STAGING"
ditto "$OUT_DIR/Kuberdev.app" "$STAGING/Kuberdev.app"
ln -s /Applications "$STAGING/Applications"
TEMP_DMG="$TEMP_DIR/Kuberdev-$VERSION.dmg"
hdiutil create -volname "Kuberdev" -srcfolder "$STAGING" -format UDZO -imagekey zlib-level=9 -ov "$TEMP_DMG" >/dev/null

mkdir -p "$OUT_DIR"
if [[ -f "$DMG_FILE" ]]; then mv "$DMG_FILE" "$TEMP_DIR/previous.dmg"; fi
mv "$TEMP_DMG" "$DMG_FILE"

if [[ "$RELEASE_BUILD" == "1" ]]; then
  IDENTITY="${CSC_NAME:-}"
  if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$({ security find-identity -v -p codesigning 2>/dev/null || true; } | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1)"
  fi
  codesign --force --timestamp --sign "$IDENTITY" "$DMG_FILE"
  if [[ -n "${APPLE_API_KEY:-}" ]]; then
    xcrun notarytool submit "$DMG_FILE" --key "$APPLE_API_KEY" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER" --wait
  else
    xcrun notarytool submit "$DMG_FILE" --apple-id "$APPLE_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD" --team-id "$APPLE_TEAM_ID" --wait
  fi
  xcrun stapler staple "$DMG_FILE"
fi

REQUIRE_RELEASE="$RELEASE_BUILD" "$SCRIPT_DIR/verify-dmg.sh"
echo "Built native Zig DMG: $DMG_FILE"
