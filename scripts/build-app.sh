#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${KUBERDEV_OUT_DIR:-${CLUSTER_OUT_DIR:-$ROOT_DIR/dist/macos}}"
APP_DIR="$OUT_DIR/Kuberdev.app"
CONTENTS_DIR="$APP_DIR/Contents"
# The version is set in build.zig.zon only.
VERSION="$(sed -n 's/^    \.version = "\(.*\)",$/\1/p' "$ROOT_DIR/build.zig.zon")"
# The oldest macOS the app opens on. Zig and the bundled terminal library both need 13.0, so that is the floor.
MIN_MACOS="13.0"
# Ghostty's terminal library for each CPU, as vendor/myzig-terminal/src/myzig-plugin.json pins them.
EXPECTED_GHOSTTY_ARM64_SHA="6f385d3221f8c776ba40530db9baf8c71478907897959849896eeb0ddbf16b41"
EXPECTED_GHOSTTY_X86_64_SHA="421e98d2683b39555209c59395655b4a217da0382e7669c92f6dff3949832664"
RELEASE_BUILD="${KUBERDEV_RELEASE:-${CLUSTER_RELEASE:-0}}"
TEMP_DIR="$(mktemp -d -t kuberdev-zig-app)"
cleanup() { rm -rf "$TEMP_DIR"; }
trap cleanup EXIT INT TERM

[[ "$(uname -s)" == "Darwin" ]] || { echo "Kuberdev.app must be built on macOS." >&2; exit 1; }

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "No version in build.zig.zon." >&2; exit 1; }

cd "$ROOT_DIR"
check_sha() {
  [[ -f "$1" ]] || { echo "Ghostty runtime not found: $1" >&2; exit 1; }
  [[ "$(shasum -a 256 "$1" | awk '{print $1}')" == "$2" ]] || { echo "Ghostty runtime checksum mismatch: $1" >&2; exit 1; }
}
check_sha "$ROOT_DIR/resources/libghostty-vt.dylib" "$EXPECTED_GHOSTTY_ARM64_SHA"
check_sha "$ROOT_DIR/resources/libghostty-vt-x86_64.dylib" "$EXPECTED_GHOSTTY_X86_64_SHA"

# myzig with vendor/patches applied: Intel Macs need a different Objective-C call for methods that
# return a large struct. `zig build --fork` uses the patched copy in place of the fetched package.
zig build --fetch
MYZIG_HASH="$(sed -n 's/^ *\.hash = "\(myzig-[^"]*\)",$/\1/p' build.zig.zon)"
MYZIG_PACKAGE="$ROOT_DIR/zig-pkg/$MYZIG_HASH"
[[ -d "$MYZIG_PACKAGE" ]] || { echo "myzig package not found: $MYZIG_PACKAGE" >&2; exit 1; }
MYZIG_FORK="$TEMP_DIR/myzig"
ditto "$MYZIG_PACKAGE" "$MYZIG_FORK"
for patch_file in "$ROOT_DIR"/vendor/patches/myzig-*.patch; do
  patch --quiet --forward -p1 -d "$MYZIG_FORK" < "$patch_file"
done

# One build per CPU, joined into one universal executable and library.
# Symbols stay in the binary so crash stack traces in the session log name the code.
# Without the target, Zig stamps the binary with this machine's own macOS version and older Macs refuse to open it.
for arch in aarch64 x86_64; do
  zig build -Doptimize=ReleaseFast -Dstrip=false "-Dtarget=${arch}-macos.${MIN_MACOS}" --fork="$MYZIG_FORK" --prefix "$TEMP_DIR/$arch"
  [[ -x "$TEMP_DIR/$arch/bin/Kuberdev" ]] || { echo "Release executable not found for $arch." >&2; exit 1; }
done
BINARY="$TEMP_DIR/Kuberdev"
GHOSTTY="$TEMP_DIR/libghostty-vt.dylib"
lipo -create -output "$BINARY" "$TEMP_DIR/aarch64/bin/Kuberdev" "$TEMP_DIR/x86_64/bin/Kuberdev"
lipo -create -output "$GHOSTTY" "$ROOT_DIR/resources/libghostty-vt.dylib" "$ROOT_DIR/resources/libghostty-vt-x86_64.dylib"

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
  <key>CFBundleVersion</key><string>${VERSION}</string>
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

for file in Kuberdev libghostty-vt.dylib; do
  for arch in arm64 x86_64; do
    [[ " $(lipo -archs "$STAGED_APP/Contents/MacOS/$file") " == *" $arch "* ]] || { echo "$file has no $arch code." >&2; exit 1; }
    FILE_MIN_MACOS="$(otool -arch "$arch" -l "$STAGED_APP/Contents/MacOS/$file" | awk '/LC_BUILD_VERSION/ {found=1} found && $1 == "minos" {print $2; exit}')"
    [[ "$FILE_MIN_MACOS" == "$MIN_MACOS" ]] || { echo "$file ($arch) needs macOS $FILE_MIN_MACOS, expected $MIN_MACOS." >&2; exit 1; }
  done
done
otool -L "$STAGED_APP/Contents/MacOS/Kuberdev" | grep -q '/AppKit.framework/'
otool -L "$STAGED_APP/Contents/MacOS/Kuberdev" | grep -q '/Metal.framework/'
if otool -L "$STAGED_APP/Contents/MacOS/Kuberdev" | grep -Eq '/(WebKit|JavaScriptCore|SwiftUI)\.framework/'; then
  echo "A forbidden web or SwiftUI framework is linked." >&2
  exit 1
fi
SMOKE_OUTPUT="$("$STAGED_APP/Contents/MacOS/Kuberdev" --kuberdev-smoke-test)"
[[ "$SMOKE_OUTPUT" == "Kuberdev native Zig macOS application ${VERSION}" ]] || { echo "Executable smoke test failed: $SMOKE_OUTPUT" >&2; exit 1; }
# The Intel half too, where Rosetta can run it.
if arch -x86_64 /usr/bin/true 2>/dev/null; then
  SMOKE_OUTPUT="$(arch -x86_64 "$STAGED_APP/Contents/MacOS/Kuberdev" --kuberdev-smoke-test)"
  [[ "$SMOKE_OUTPUT" == "Kuberdev native Zig macOS application ${VERSION}" ]] || { echo "Intel smoke test failed: $SMOKE_OUTPUT" >&2; exit 1; }
fi

mkdir -p "$OUT_DIR"
if [[ -e "$APP_DIR" ]]; then mv "$APP_DIR" "$TEMP_DIR/previous.app"; fi
mv "$STAGED_APP" "$APP_DIR"
echo "Built native Zig app: $APP_DIR"
