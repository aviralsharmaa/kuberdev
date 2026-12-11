#!/bin/bash
# Retakes the README pictures. The app runs headless against a made-up cluster ("prod-use1",
# an online shop on acme.example) served by demo-cluster.py, so no real cluster, account or
# name ever appears in a picture and nothing is contacted.
#
#   zig build -Doptimize=ReleaseFast && ./scripts/screenshots/make.sh
#
# Writes resources/screenshots/*.png (the hero and six cards) and resources/screenshots/raw/.
# Needs python3 and rsvg-convert (brew install librsvg).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BIN="$ROOT/zig-out/bin/Kuberdev"
OUT="$ROOT/resources/screenshots"
WORK="$(mktemp -d -t kuberdev-screenshots)"
trap 'rm -rf "$WORK"' EXIT INT TERM
[[ -x "$BIN" ]] || { echo "Build the app first: zig build -Doptimize=ReleaseFast" >&2; exit 1; }

# The app looks for kubectl and aws in $HOME/bin first, so a throwaway home holds the stand-ins.
mkdir -p "$WORK/home/bin" "$WORK/home/Library/Logs" "$WORK/shots" "$OUT/raw"
for tool in kubectl aws; do
  printf '#!/bin/sh\nexec /usr/bin/python3 "%s/demo-cluster.py" %s "$@"\n' "$HERE" "$tool" > "$WORK/home/bin/$tool"
  chmod +x "$WORK/home/bin/$tool"
done

# shot NAME SCRIPT [ENV=VALUE ...]: one screenshot. A click on a picture or a tab is a drag
# that starts and ends on the same point, in window points.
shot() {
  local name="$1" script="$2"; shift 2
  env HOME="$WORK/home" "$@" "$BIN" "--myzig-snapshot=$WORK/shots/$name" --myzig-wait=5 "--myzig-script=$script" >/dev/null 2>&1
  [[ -f "$WORK/shots/$name" ]] || { echo "No screenshot for $name" >&2; exit 1; }
}

shot chain.png "frames:4;drag:1174,349>1174,349;frames:5;shortcut:f;frames:10" KUBERDEV_ROUTE=topology KUBERDEV_NS=payments
shot route.png "frames:4;click:shop.acme.example;frames:10;click:MAP;frames:2;click:✕;frames:2;click:COLLAPSE;frames:2;resize:2640x700;frames:4;shortcut:f;frames:10" KUBERDEV_ROUTE=aws/dns KUBERDEV_NS=web
shot overview-dark.png "frames:6" KUBERDEV_ROUTE=overview KUBERDEV_THEME=dark
shot overview-light.png "frames:6" KUBERDEV_ROUTE=overview KUBERDEV_THEME=light
shot settings.png "frames:4;click:SETTINGS;frames:6" KUBERDEV_ROUTE=overview KUBERDEV_THEME=dark
shot inspector.png "frames:4;click:payments-worker;frames:6" KUBERDEV_ROUTE=topology KUBERDEV_NS=payments
# Made-up plugin settings (example.com, a placeholder webhook), for the Plugins tab only.
printf 'slack\ton\nslack_alerts\ton\nslack_webhook\thttps://hooks.slack.com/services/T0000000/B0000000/example\nsignoz\ton\nsignoz_url\thttps://signoz.acme.example\nsignoz_key\texample-key-0000\n' > "$WORK/plugins.tsv"
shot plugins.png "frames:6" KUBERDEV_ROUTE=settings/plugins KUBERDEV_PLUGINS="$WORK/plugins.tsv"
shot aws.png "resize:1180x760;frames:8" KUBERDEV_ROUTE=aws/tg
shot pods-light.png "frames:6" KUBERDEV_ROUTE=resources/pods KUBERDEV_THEME=light

python3 "$HERE/compose.py" "$WORK/shots" "$ROOT/resources/logos/png" "$OUT"
cp "$WORK"/shots/*.png "$OUT/raw/"
echo "Wrote $OUT"
