# Cluster for macOS, written in Zig

Cluster is a native Kubernetes and AWS desktop workspace built with Zig 0.17.1.
It uses an AppKit window, Metal rendering, native controls and a native PTY.

## Stack

- Zig 0.17.1
- myzig 0.1.28 pinned to commit `42908ee95fe8d17b62d9e39841d35716e5d3c2fb`
- AppKit and Metal native UI
- myzig terminal plugin with a PTY and checksum-pinned libghostty-vt
- `kubectl` for kubeconfig authentication, RBAC, exec and port-forward behavior
- AWS CLI for existing profiles, IAM Identity Center sessions and IAM permissions

The application executable has no Swift, SwiftUI, Electron, React, HTML,
JavaScript, webview, WebKit or JavaScriptCore dependency.

## Features

- Kubernetes Pods, Nodes, Namespaces, Network, ConfigMaps, Secret metadata,
  Events, Storage, Autoscaling and Workloads
- Namespace filters, clickable row context and exact Service port-forward commands
- Live CPU and memory metrics, requests and limits, OOMKilled and restart alerts,
  owner context, Service-to-Pod mapping, HPA/VPA context and donut charts
- AWS load balancers, listeners, rules, target groups, target health, ACM, VPCs,
  subnets, security groups, WAF and Route 53
- Resizable bottom PTY terminal with multiple tabs, terminal-native Tab completion,
  stop/clear controls and a protected launcher for mutation confirmation and the
  macOS administrator prompt
- Native arm64 `.app` and DMG packaging

Cluster only requests Kubernetes Secret metadata. It never asks `kubectl` for
Secret `data` or `stringData` fields.

## Build and test

```bash
cd zig
zig build
zig build test
zig build test-core
zig build test-terminal
zig build run
```

## Build the macOS app and DMG

```bash
cd zig
./scripts/build-dmg.sh
```

Outputs:

- `dist/macos-aarch64/Cluster.app`
- `dist/macos-aarch64/Cluster-0.7.0-arm64.dmg`

The default build is ad-hoc signed. For Developer ID signing and notarization,
set `CLUSTER_RELEASE=1` and provide the Apple credentials accepted by
`scripts/build-dmg.sh`.

## Migration rule

The working Swift release remains on `main` until this branch passes parity
checks and the Zig DMG is verified. Swift source is removed only when the Zig
application replaces it on the release branch.
