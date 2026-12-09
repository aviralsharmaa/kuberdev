#!/bin/bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_DIR="$(mktemp -d -t cluster-native-checks)"
cleanup() {
  rm -rf "$TEMP_DIR"
}
trap cleanup EXIT INT TERM

cd "$ROOT_DIR"
swiftc \
  -parse-as-library \
  -o "$TEMP_DIR/ClusterNativeChecks" \
  Sources/Cluster/Models/*.swift \
  Sources/Cluster/Infrastructure/ToolLocator.swift \
  Sources/Cluster/Infrastructure/ProcessRunner.swift \
  Sources/Cluster/Infrastructure/EmbeddedTerminalSession.swift \
  Sources/Cluster/Infrastructure/TerminalWorkspace.swift \
  Sources/Cluster/Infrastructure/Kubernetes/*.swift \
  Sources/Cluster/Infrastructure/AWS/*.swift \
  Tests/NativeChecks/main.swift

"$TEMP_DIR/ClusterNativeChecks"
