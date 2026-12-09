#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
DMG_FILE="$DIST_DIR/Cluster-0.7.0-arm64.dmg"
RELEASE_BUILD="${CLUSTER_RELEASE:-0}"
TEMP_DIR="$(mktemp -d -t cluster-dmg-build)"
cleanup() {
  rm -rf "$TEMP_DIR"
}
trap cleanup EXIT INT TERM

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Cluster DMG must be built on macOS." >&2
  exit 1
fi

if [[ "$RELEASE_BUILD" == "1" ]]; then
  if ! {
    [[ -n "${APPLE_API_KEY:-}" && -n "${APPLE_API_KEY_ID:-}" && -n "${APPLE_API_ISSUER:-}" ]] ||
      [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]];
  }; then
    echo "Apple notarization credentials are required for a release DMG." >&2
    exit 1
  fi
fi

cd "$ROOT_DIR"
"$SCRIPT_DIR/build-app.sh"

STAGING_DIR="$TEMP_DIR/Cluster"
mkdir -p "$STAGING_DIR"
ditto "$DIST_DIR/Cluster.app" "$STAGING_DIR/Cluster.app"
ln -s /Applications "$STAGING_DIR/Applications"

TEMP_DMG="$TEMP_DIR/Cluster-0.7.0-arm64.dmg"
hdiutil create \
  -volname "Cluster" \
  -srcfolder "$STAGING_DIR" \
  -format UDZO \
  -imagekey zlib-level=9 \
  -ov \
  "$TEMP_DMG" >/dev/null

mkdir -p "$DIST_DIR"
if [[ -f "$DMG_FILE" ]]; then
  mv "$DMG_FILE" "$TEMP_DIR/previous.dmg"
fi
mv "$TEMP_DMG" "$DMG_FILE"

if [[ "$RELEASE_BUILD" == "1" ]]; then
  SIGNING_IDENTITY="$({ security find-identity -v -p codesigning 2>/dev/null || true; } | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1)"
  codesign --force --timestamp --sign "${CSC_NAME:-$SIGNING_IDENTITY}" "$DMG_FILE"

  if [[ -n "${APPLE_API_KEY:-}" ]]; then
    xcrun notarytool submit "$DMG_FILE" \
      --key "$APPLE_API_KEY" \
      --key-id "$APPLE_API_KEY_ID" \
      --issuer "$APPLE_API_ISSUER" \
      --wait
  else
    xcrun notarytool submit "$DMG_FILE" \
      --apple-id "$APPLE_ID" \
      --password "$APPLE_APP_SPECIFIC_PASSWORD" \
      --team-id "$APPLE_TEAM_ID" \
      --wait
  fi
  xcrun stapler staple "$DMG_FILE"
fi

REQUIRE_RELEASE="$RELEASE_BUILD" "$SCRIPT_DIR/verify-dmg.sh"
echo "Built native DMG: $DMG_FILE"
