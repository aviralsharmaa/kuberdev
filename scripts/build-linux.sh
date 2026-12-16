#!/bin/bash
# Builds Kuberdev for Ubuntu 22.04 and 24.04: one .deb per CPU and its SHA-256.
#
#   ./scripts/build-linux.sh               # amd64 and arm64
#   ./scripts/build-linux.sh amd64         # one of them
#
# Writes kuberdev_<version>_<cpu>.deb and .deb.sha256 to KUBERDEV_OUT_DIR (dist/linux by default).
# The app is built against glibc 2.35 (Ubuntu 22.04), so newer systems run it as well. GTK 3 is
# loaded when the app starts, so the binary links nothing but libc. Needs zig and dpkg-deb.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${KUBERDEV_OUT_DIR:-$ROOT_DIR/dist/linux}"
VERSION="$(sed -n 's/^    \.version = "\(.*\)",$/\1/p' "$ROOT_DIR/build.zig.zon")"
GLIBC="2.35"
ICON="$ROOT_DIR/src/logos/06-gada-prompt-dock.png"

[[ -n "$VERSION" ]] || { echo "No version in build.zig.zon" >&2; exit 1; }
command -v dpkg-deb >/dev/null || { echo "dpkg-deb is needed (Debian or Ubuntu)" >&2; exit 1; }
if [[ $# -gt 0 ]]; then ARCHES=("$@"); else ARCHES=(amd64 arm64); fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT_DIR"

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi
}

for arch in "${ARCHES[@]}"; do
  case "$arch" in
    amd64) zig_cpu=x86_64 ;;
    arm64) zig_cpu=aarch64 ;;
    *) echo "Unknown CPU '$arch': amd64 or arm64" >&2; exit 1 ;;
  esac
  prefix="$WORK/$arch/prefix"
  root="$WORK/$arch/root"
  (cd "$ROOT_DIR" && zig build -Dtarget="$zig_cpu-linux-gnu.$GLIBC" -Doptimize=ReleaseFast -Dstrip=true --prefix "$prefix")

  # /usr/lib/kuberdev holds the app and Ghostty's terminal library, which it loads from beside itself.
  install -Dm755 "$prefix/bin/Kuberdev" "$root/usr/lib/kuberdev/Kuberdev"
  install -Dm644 "$prefix/bin/libghostty-vt.so" "$root/usr/lib/kuberdev/libghostty-vt.so"
  mkdir -p "$root/usr/bin"
  ln -s ../lib/kuberdev/Kuberdev "$root/usr/bin/kuberdev"
  install -Dm644 "$ICON" "$root/usr/share/icons/hicolor/512x512/apps/kuberdev.png"
  install -Dm644 /dev/stdin "$root/usr/share/applications/kuberdev.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Kuberdev
GenericName=Kubernetes and AWS viewer
Comment=See what is wrong in a Kubernetes cluster and the AWS in front of it
Exec=kuberdev
Icon=kuberdev
Terminal=false
Categories=Development;Utility;
Keywords=kubernetes;kubectl;k8s;eks;aws;cluster;
StartupWMClass=Kuberdev
EOF

  size_kb="$(du -sk "$root/usr" | cut -f1)"
  install -Dm644 /dev/stdin "$root/DEBIAN/control" <<EOF
Package: kuberdev
Version: $VERSION
Architecture: $arch
Maintainer: Aviral Sharma <71272614+aviralsharmaa@users.noreply.github.com>
Installed-Size: $size_kb
Depends: libc6 (>= $GLIBC), libgtk-3-0 | libgtk-3-0t64, xdg-utils
Section: devel
Priority: optional
Homepage: https://kuberdev.in
Description: Kubernetes and AWS viewer
 Shows what is wrong in a Kubernetes cluster and the AWS in front of it, and
 traces each problem from the load balancer to the pod. It reads through the
 kubectl and AWS CLI on the computer, signed in as the user, and changes
 nothing unless a command is typed in its terminal and confirmed.
EOF

  deb="kuberdev_${VERSION}_${arch}.deb"
  dpkg-deb --root-owner-group -Zxz --build "$root" "$OUT_DIR/$deb" >/dev/null
  (cd "$OUT_DIR" && sha256 "$deb" > "$deb.sha256")
  echo "Built $OUT_DIR/$deb ($(du -h "$OUT_DIR/$deb" | cut -f1)) · $(cut -c1-16 "$OUT_DIR/$deb.sha256")…"
done
