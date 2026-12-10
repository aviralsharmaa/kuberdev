# Goldfish

![Goldfish](resources/goldfish-wordmark.png)

Goldfish is a native macOS workspace for Kubernetes and its connected AWS infrastructure. It is written entirely in Zig 0.17.1 and uses an AppKit window, Metal rendering, native controls, and a native PTY.

## Stack

- Zig 0.17.1
- myzig 0.1.28 pinned to commit `42908ee95fe8d17b62d9e39841d35716e5d3c2fb`
- AppKit and Metal native UI
- Vendored myzig terminal plugin with a PTY and checksum-pinned libghostty-vt
- `kubectl` for kubeconfig authentication, RBAC, exec, and port-forward behavior
- AWS CLI for existing profiles, IAM Identity Center sessions, and IAM permissions

The application and repository contain no Swift, SwiftUI, Electron, React, HTML, JavaScript, webview, WebKit, or JavaScriptCore application code.

## Features

- Goldfish navy-and-orange interface using the supplied monster icon and wordmark
- Kubernetes Pods, Nodes, Namespaces, Network, ConfigMaps, Secret metadata, Events, Storage, Autoscaling, and Workloads
- Kubeconfig context switching, namespace filters, text search, clickable row context, and exact Service port-forward commands
- Live CPU and memory metrics, requests and limits, OOMKilled and restart alerts, owner context, Service-to-Pod mapping, HPA/VPA context, and donut charts
- AWS load balancers, listeners, listener rules, target groups, target health, ACM, VPCs, subnets, security groups, regional and CloudFront WAF, and Route 53
- Multi-cluster manager with safe kubeconfig-source import, context preview, conflict handling, and per-cluster state
- Mandatory Kubernetes-to-AWS topology with resource explorer, graph, inspector, table fallback, and bounded multi-cluster comparison
- Kubernetes Ingress-to-AWS load-balancer deployment links
- Resizable bottom PTY terminal with multiple tabs, terminal-native Tab completion, stop/clear controls, mutation confirmation, and a protected `sudo` launcher using the macOS administrator prompt
- Finder-safe discovery of Homebrew, user, application-managed, Docker, OrbStack, Rancher Desktop, MacPorts, and system tool locations
- Native arm64 `.app` and DMG packaging with optional Developer ID signing and notarization

Goldfish requests Kubernetes Secret metadata only. It never asks `kubectl` for Secret `data` or `stringData` fields.

## Requirements

- Apple Silicon Mac running macOS 14 or newer
- Zig 0.17.1 for source builds
- `kubectl` and a configured kubeconfig for Kubernetes inventory
- Metrics Server for live CPU and memory values
- AWS CLI v2 and an authenticated profile for AWS inventory

## Build and test

```bash
zig build
zig build test
zig build test-core
zig build test-terminal
zig build run
```

Or use the Make targets:

```bash
make build
make test
make run
```

## Build the macOS app and DMG

```bash
make app
make dmg
make verify
```

Outputs:

- `dist/macos-aarch64/Goldfish.app`
- `dist/macos-aarch64/Goldfish-0.7.0-arm64.dmg`

The default package is ad-hoc signed for local use. Public distribution requires a Developer ID Application certificate and Apple notarization credentials:

```bash
GOLDFISH_RELEASE=1 make dmg
```

Do not commit AWS access keys, kubeconfig contents, signing certificates, or notarization passwords.

## Design direction review

Seven design-system directions and a remapped clickable product prototype are available in [`design-options/`](design-options/README.md). Open [`design-options/remapped-ui/index.html`](design-options/remapped-ui/index.html) to review the proposed sidebar, resource-to-topology routing, AWS flow, cluster management, and terminal behavior. The production UI should not be redesigned again until this flow is approved and its functional acceptance checklist is applied.
