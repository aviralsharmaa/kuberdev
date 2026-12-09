#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/Cluster.app"
CONTENTS_DIR="$APP_DIR/Contents"
RELEASE_BUILD="${CLUSTER_RELEASE:-0}"
OLD_ROOT=""
cleanup() {
  if [[ -n "$OLD_ROOT" ]]; then
    rm -rf "$OLD_ROOT"
  fi
}
trap cleanup EXIT INT TERM

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Cluster.app must be built on macOS." >&2
  exit 1
fi

cd "$ROOT_DIR"
swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
BINARY="$BIN_DIR/Cluster"
if [[ ! -x "$BINARY" ]]; then
  echo "Release binary not found: $BINARY" >&2
  exit 1
fi

mkdir -p "$DIST_DIR"
if [[ -e "$APP_DIR" ]]; then
  OLD_ROOT="$(mktemp -d -t cluster-old-app)"
  mv "$APP_DIR" "$OLD_ROOT/Cluster.app"
fi
mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Resources"
ditto "$BINARY" "$CONTENTS_DIR/MacOS/Cluster"
ditto "$ROOT_DIR/Config/Info.plist" "$CONTENTS_DIR/Info.plist"
ditto "$ROOT_DIR/Assets/Cluster.icns" "$CONTENTS_DIR/Resources/Cluster.icns"
chmod 755 "$CONTENTS_DIR/MacOS/Cluster"
plutil -lint "$CONTENTS_DIR/Info.plist" >/dev/null

if [[ "$RELEASE_BUILD" == "1" ]]; then
  SIGNING_IDENTITY="$({ security find-identity -v -p codesigning 2>/dev/null || true; } | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1)"
  if [[ -z "$SIGNING_IDENTITY" ]]; then
    echo "A Developer ID Application certificate is required for a release build." >&2
    exit 1
  fi
  codesign --force --deep --options runtime --timestamp --sign "${CSC_NAME:-$SIGNING_IDENTITY}" "$APP_DIR"
else
  codesign --force --deep --sign - "$APP_DIR"
fi

codesign --verify --deep --strict "$APP_DIR"
if [[ "$(lipo -archs "$CONTENTS_DIR/MacOS/Cluster")" != *"arm64"* ]]; then
  echo "Cluster executable is not arm64." >&2
  exit 1
fi

echo "Built native app: $APP_DIR"
