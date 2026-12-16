#!/bin/bash
# Uses the installed Kuberdev (sudo apt install ./kuberdev_<version>_<cpu>.deb) as a person would,
# against the made-up cluster of scripts/screenshots/demo-cluster.py, on a virtual display:
#
#   ./scripts/test-linux.sh [out-dir]
#
# Checks that it starts from the menu's command with its name on the window, loads the cluster,
# that the terminal takes what is typed, and that it quits with a terminal open. Needs Xvfb,
# xwininfo (x11-utils) and python3. Leaves the screenshots and the log in out-dir.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${1:-$(mktemp -d)}"
WORK="$(mktemp -d)"
mkdir -p "$OUT"
trap 'kill "${XVFB:-0}" 2>/dev/null || true; rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; cp "$WORK"/home/.local/state/kuberdev/kuberdev.log "$OUT/" 2>/dev/null || true; exit 1; }

command -v kuberdev >/dev/null || fail "kuberdev is not installed"
kuberdev --kuberdev-smoke-test | grep -q "Linux application" || fail "the smoke test did not answer"

# kubectl and aws are looked for in $HOME/bin first: a throwaway home holds the stand-ins.
mkdir -p "$WORK/home/bin"
for tool in kubectl aws; do
  printf '#!/bin/sh\nexec python3 "%s/screenshots/demo-cluster.py" %s "$@"\n' "$HERE" "$tool" > "$WORK/home/bin/$tool"
  chmod +x "$WORK/home/bin/$tool"
done
export HOME="$WORK/home" SHELL=/bin/bash DISPLAY=:77
Xvfb :77 -screen 0 1600x1000x24 >/dev/null 2>&1 & XVFB=$!
sleep 1

# The window, started the way the desktop entry starts it.
kuberdev >/dev/null 2>&1 & app=$!
for _ in $(seq 1 30); do
  win="$(xwininfo -root -tree 2>/dev/null | grep '"Kuberdev": ("kuberdev" "Kuberdev")' | grep -o '0x[0-9a-f]*' | head -1 || true)"
  [[ -n "$win" ]] && break
  sleep 1
done
kill "$app" 2>/dev/null || true
wait "$app" 2>/dev/null || true
[[ -n "$win" ]] || fail "no window titled Kuberdev with class kuberdev/Kuberdev"
echo "ok: window \"Kuberdev\", class kuberdev/Kuberdev"

# The Overview of the demo cluster.
timeout 90 kuberdev "--myzig-snapshot=$OUT/overview.png" --myzig-wait=5 "--myzig-script=frames:8" >/dev/null 2>&1 || fail "the Overview run did not finish"
[[ -s "$OUT/overview.png" ]] || fail "no Overview screenshot"
grep -q "loaded prod-use1" "$HOME/.local/state/kuberdev/kuberdev.log" || fail "the demo cluster did not load"
echo "ok: loaded the demo cluster · $(grep -o 'Ubuntu[^·]*' "$HOME/.local/state/kuberdev/kuberdev.log" | head -1 | sed 's/ *$//')"

# The terminal: a typed command reaches the shell, and the app quits with the terminal open.
timeout 90 kuberdev --kuberdev-open-terminal "--myzig-snapshot=$OUT/terminal.png" --myzig-wait=5 \
  "--myzig-script=live:3;type:echo typed-in-kuberdev > $WORK/marker;key:enter;live:2" >/dev/null 2>&1 \
  || fail "the terminal run did not finish (exit $?)"
[[ "$(cat "$WORK/marker" 2>/dev/null)" == "typed-in-kuberdev" ]] || fail "what was typed did not reach the terminal's shell"
echo "ok: the terminal ran what was typed, and Kuberdev quit with it open"
cp "$HOME/.local/state/kuberdev/kuberdev.log" "$OUT/"
echo "Screenshots and the log: $OUT"
