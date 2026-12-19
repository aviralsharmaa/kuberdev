#!/bin/bash
# Pictures of the Dashboards pages, headless, against the made-up cluster and a loopback-only
# stand-in for SigNoz that serves the pinned answers in src/dashboards/fixtures/.
#
#   zig build && ./scripts/screenshots/dashboards.sh [OUT_DIR]
#
# Nothing real is contacted: HOME is a scratch folder, kubectl and aws are stand-ins, the SigNoz
# address is 127.0.0.1 and the key is made up.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BIN="$ROOT/zig-out/bin/Kuberdev"
OUT="${1:-$HOME/Developer/tmp/dash-shots}"
WORK="$(mktemp -d -t kuberdev-dash)"
PORT=$((20000 + RANDOM % 20000))
python3 "$HERE/signoz-standin.py" "$PORT" >"$WORK/standin.log" 2>&1 &
STANDIN=$!
trap 'kill $STANDIN 2>/dev/null || true; rm -rf "$WORK"' EXIT INT TERM
[[ -x "$BIN" ]] || { echo "Build the app first: zig build" >&2; exit 1; }
mkdir -p "$OUT" "$WORK/home/bin" "$WORK/home/Library/Logs" "$WORK/dash/examples"
for tool in kubectl aws; do
  printf '#!/bin/sh\nexec /usr/bin/python3 "%s/demo-cluster.py" %s "$@"\n' "$HERE" "$tool" > "$WORK/home/bin/$tool"
  chmod +x "$WORK/home/bin/$tool"
done
printf 'signoz\ton\nsignoz_url\thttp://127.0.0.1:%s\nsignoz_key\texample-key-0000\n' "$PORT" > "$WORK/plugins.tsv"
printf 'signoz\toff\n' > "$WORK/plugins-off.tsv"
cp "$ROOT"/docs/dashboards/examples/*.dashboard.json "$WORK/dash/"
[[ -f "$WORK/dash/service-health.dashboard.json" ]] || { echo "examples missing" >&2; exit 1; }
# Files for the error states.
cp "$HERE/dashboards-broken.dashboard.json" "$WORK/dash/broken.dashboard.json" 2>/dev/null || true
for i in $(seq 1 40); do grep -q ready "$WORK/standin.log" && break; sleep 0.1; done

# shot NAME SCRIPT [ENV=VALUE ...]
shot() {
  local name="$1" script="$2"; shift 2
  env HOME="$WORK/home" KUBERDEV_DASHBOARDS="$WORK/dash" KUBERDEV_PLUGINS="$WORK/plugins.tsv" KUBERDEV_CONTEXT=prod-use1 "$@" \
    "$BIN" "--myzig-snapshot=$OUT/$name" --myzig-wait=6 "--myzig-script=$script" >/dev/null 2>&1 || true
  [[ -f "$OUT/$name" ]] && echo "wrote $OUT/$name" || echo "NO PICTURE for $name" >&2
}

shot b1-service-health.png "frames:400" KUBERDEV_ROUTE=dashboards KUBERDEV_DASH=service-health KUBERDEV_NS=payments
shot b1b-pod-error-logs.png "frames:400" KUBERDEV_ROUTE=dashboards KUBERDEV_DASH=pod-error-logs KUBERDEV_NS=payments
shot b1c-ingress.png "frames:400" KUBERDEV_ROUTE=dashboards KUBERDEV_DASH=ingress-alb
shot b3-ask.png "frames:400" KUBERDEV_ROUTE=dashboards KUBERDEV_DASH=service-health KUBERDEV_DASH_OPEN=ask
shot b4-review.png "frames:400" KUBERDEV_ROUTE=dashboards KUBERDEV_DASH=service-health KUBERDEV_DASH_OPEN=review
shot b5-panel.png "frames:400" KUBERDEV_ROUTE=dashboards KUBERDEV_DASH=service-health KUBERDEV_DASH_OPEN=panel:5
shot b6-errors.png "frames:400" KUBERDEV_ROUTE=dashboards KUBERDEV_DASH=broken
shot b7-widgets.png "frames:20" KUBERDEV_ROUTE=dashboards KUBERDEV_DASH_OPEN=widgets
shot b8-settings.png "resize:1480x2000;frames:30" KUBERDEV_ROUTE=settings/plugins
mkdir -p "$WORK/empty"
shot b2-empty.png "frames:30" KUBERDEV_ROUTE=dashboards KUBERDEV_DASHBOARDS="$WORK/empty"
shot b2b-not-connected.png "frames:30" KUBERDEV_ROUTE=dashboards KUBERDEV_DASHBOARDS="$WORK/empty" KUBERDEV_PLUGINS="$WORK/plugins-off.tsv"
