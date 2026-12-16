#!/bin/bash
# Builds everything a release needs, in one folder:
#
#   Kuberdev-<version>.dmg          the app, one build for Apple silicon and Intel
#   Kuberdev-<version>.dmg.sha256   its checksum
#   update.txt                      what installed copies read to learn about the release
#   release-notes.md                the text for the GitHub release
#
# It also brings website/index.html up to the release (version, download, checksum, changelog).
# .github/workflows/release.yml runs it when a new version reaches main, publishes the release and,
# when the repository has a Netlify token, the website.
#
# The notes in update.txt and release-notes.md are this version's lines from CHANGELOG.md. A
# release cannot be built without them, and they have to be short: the app shows them in a small
# notice. Publish all three files together, or installed copies never hear about the release:
#
#   gh release create v<version> --title "Kuberdev <version>" --notes-file release-notes.md \
#     Kuberdev-<version>.dmg Kuberdev-<version>.dmg.sha256 update.txt
#
# The Linux packages come from scripts/build-linux.sh and are attached to the same release.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${KUBERDEV_OUT_DIR:-$ROOT_DIR/dist/macos}"
MAX_NOTES=8
MAX_NOTE_LENGTH=140

cd "$ROOT_DIR"
VERSION="$(sed -n 's/^    \.version = "\(.*\)",$/\1/p' build.zig.zon)"
MIN_MACOS="$(sed -n 's/^MIN_MACOS="\(.*\)"$/\1/p' scripts/build-app.sh)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "No version in build.zig.zon." >&2; exit 1; }

# "## [0.10.0] - 2026-12-11", then "### Added", "### Changed" or "### Fixed" and one "- " line
# per change. The app gets the lines; the GitHub release gets the section as it is written.
DATE="$(awk -v v="[$VERSION]" '$1 == "##" && $2 == v { print $4 }' CHANGELOG.md)"
NOTES="$(awk -v v="[$VERSION]" '$1 == "##" { on = ($2 == v) } on && /^- / { print substr($0, 3) }' CHANGELOG.md)"
SECTION="$(awk -v v="[$VERSION]" '$1 == "##" { on = ($2 == v); next } /^\[[0-9.]+\]: / { on = 0 } on' CHANGELOG.md | sed -e '/./,$!d' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"
[[ "$DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "CHANGELOG.md has no \"## [$VERSION] - YYYY-MM-DD\" heading." >&2; exit 1; }
grep -q "^\[$VERSION\]: https://github.com/aviralsharmaa/kuberdev/releases/tag/v$VERSION\$" CHANGELOG.md || { echo "CHANGELOG.md has no link for [$VERSION] at its end." >&2; exit 1; }
[[ -n "$NOTES" ]] || { echo "CHANGELOG.md lists no changes for $VERSION." >&2; exit 1; }
COUNT="$(printf '%s\n' "$NOTES" | wc -l | tr -d ' ')"
(( COUNT <= MAX_NOTES )) || { echo "$VERSION has $COUNT changelog lines; the update notice shows at most $MAX_NOTES." >&2; exit 1; }
while IFS= read -r line; do
  (( ${#line} <= MAX_NOTE_LENGTH )) || { echo "Changelog line over $MAX_NOTE_LENGTH characters: $line" >&2; exit 1; }
  [[ "$line" != *$'\t'* ]] || { echo "Changelog line has a tab in it: $line" >&2; exit 1; }
done <<< "$NOTES"

KUBERDEV_OUT_DIR="$OUT_DIR" "$SCRIPT_DIR/build-dmg.sh"

DMG_NAME="Kuberdev-$VERSION.dmg"
SHA="$(shasum -a 256 "$OUT_DIR/$DMG_NAME" | awk '{ print $1 }')"
SIZE_MB="$(awk -v b="$(stat -f %z "$OUT_DIR/$DMG_NAME")" 'BEGIN { printf "%.1f", b / 1000000 }')"
printf '%s  %s\n' "$SHA" "$DMG_NAME" > "$OUT_DIR/$DMG_NAME.sha256"

{
  printf 'kuberdev-update\t1\n'
  printf 'version\t%s\n' "$VERSION"
  printf 'date\t%s\n' "$DATE"
  printf 'dmg\thttps://github.com/aviralsharmaa/kuberdev/releases/download/v%s/%s\n' "$VERSION" "$DMG_NAME"
  printf 'sha256\t%s\n' "$SHA"
  printf 'min_macos\t%s\n' "$MIN_MACOS"
  while IFS= read -r line; do printf 'note\t%s\n' "$line"; done <<< "$NOTES"
} > "$OUT_DIR/update.txt"

{
  printf '## What changed\n\n%s\n' "$SECTION"
  printf '\n## Download\n\n'
  printf '`%s` · Apple silicon and Intel, macOS %s or newer · %s MB\n\n' "$DMG_NAME" "$MIN_MACOS" "$SIZE_MB"
  printf 'SHA-256 `%s`\n\n' "$SHA"
  printf 'Have Kuberdev 0.10 or newer? It offers this update by itself: choose **Install and restart**.\n\n'
  printf '### Linux\n\n'
  printf 'Ubuntu 22.04 and 24.04: `kuberdev_%s_amd64.deb` for Intel and AMD, `kuberdev_%s_arm64.deb` for ARM, each with its SHA-256 beside it.\n\n' "$VERSION" "$VERSION"
  printf '```\nsudo apt install ./kuberdev_%s_amd64.deb\n```\n\n' "$VERSION"
  printf 'Then open **Kuberdev** from the app grid, or run `kuberdev`. When a newer version is out, Kuberdev says so and opens its release page.\n\n'
  printf '## How updates work\n\n'
  printf -- '- Kuberdev asks github.com for the newest release when it starts and every six hours. The request carries the app version and nothing about your clusters, accounts or Mac.\n'
  printf -- '- A download is accepted only from this repository, and is installed only if its SHA-256 and the app signature check out. Otherwise the installed app is left as it was.\n'
  printf -- '- The automatic check can be switched off in Settings.\n\n'
  printf '## First install on a Mac\n\n'
  printf '1. Open the DMG and drag **Kuberdev** onto **Applications**.\n'
  printf '2. This build is not notarized by Apple, so macOS refuses the first launch. Open **System Settings → Privacy & Security** and choose **Open Anyway**, or run `xattr -dr com.apple.quarantine /Applications/Kuberdev.app`.\n'
  printf '3. Kuberdev uses the `kubectl` and AWS CLI v2 already on your Mac.\n\n'
  printf 'Every release is listed in the [changelog](https://github.com/aviralsharmaa/kuberdev/blob/main/CHANGELOG.md). More about the app at [kuberdev.in](https://kuberdev.in).\n'
} > "$OUT_DIR/release-notes.md"

/usr/bin/python3 "$SCRIPT_DIR/update-website.py" "$VERSION" "$MIN_MACOS" "$SHA" "$SIZE_MB"

echo "Release files for $VERSION in $OUT_DIR:"
echo "  $DMG_NAME  $DMG_NAME.sha256  update.txt  release-notes.md"
