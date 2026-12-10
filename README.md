# Kuberdev

<img src="resources/logos/png/06-gada-prompt-256.png" width="128" alt="Kuberdev icon: a shell prompt whose cursor is Kuber's mace">

Kuberdev is a native macOS workspace for Kubernetes and its connected AWS infrastructure. It is written entirely in Zig 0.17.1 and uses an AppKit window, Metal rendering, native controls, and a native PTY.

## Stack

- Zig 0.17.1
- myzig 0.1.28 pinned to commit `42908ee95fe8d17b62d9e39841d35716e5d3c2fb`
- AppKit and Metal native UI
- Vendored myzig terminal plugin with a PTY and checksum-pinned libghostty-vt
- `kubectl` for kubeconfig authentication, RBAC, exec, and port-forward behavior
- AWS CLI for existing profiles, IAM Identity Center sessions, and IAM permissions

The application and repository contain no Swift, SwiftUI, Electron, React, HTML, JavaScript, webview, WebKit, or JavaScriptCore application code.

## Features

- Signal Graphite interface in a dark and a light appearance, where color only ever means state; switch it in Settings (⌘, or the rail footer) and it is kept for the next launch
- Kubernetes Pods, Nodes, Namespaces, Network, ConfigMaps, Secret metadata, Events, Storage, Autoscaling, and Workloads
- Kubeconfig context switching, namespace filters, text search, clickable row context, and exact Service port-forward commands
- Live CPU and memory metrics, requests and limits, OOMKilled and restart alerts, owner context, Service-to-Pod mapping, HPA/VPA context, and donut charts
- AWS load balancers, listeners, listener rules, target groups, target health, ACM, VPCs, subnets, security groups, regional and CloudFront WAF, and Route 53
- Multi-cluster manager with safe kubeconfig-source import, context preview, conflict handling, and per-cluster state
- Mandatory Kubernetes-to-AWS topology: a chain from namespace to the internet edge that opens one hop at a time, with issue paths, an inspector, a table fallback, and bounded multi-cluster comparison
- Kubernetes Ingress-to-AWS load-balancer deployment links
- Resizable bottom PTY terminal with multiple tabs, terminal-native Tab completion, stop/clear controls, mutation confirmation, and a protected `sudo` launcher using the macOS administrator prompt
- Finder-safe discovery of Homebrew, user, application-managed, Docker, OrbStack, Rancher Desktop, MacPorts, and system tool locations
- Ten app icons to choose from in Settings, each joining Lord Kuber, the developer, and the cluster; the Gada prompt is the default
- A session log for every launch, with page timings and crash traces and no tokens, Secret values, or credentials
- Native arm64 `.app` and DMG packaging with optional Developer ID signing and notarization

Kuberdev requests Kubernetes Secret metadata only. It never asks `kubectl` for Secret `data` or `stringData` fields. Secrets and ConfigMaps are both read as the API server's own table (name, type, key count, age), so their contents are never downloaded to this machine.

## The topology chain

The chain is never drawn whole. On a cluster with thousands of objects that would be both unreadable and slow, so the view shows only what has been opened:

- It starts as the namespaces alone. With one namespace picked in the filter, that namespace is already open.
- The `+N` tab on a card's right edge opens its next hop (namespace → workload → pod → service → endpoints → ingress → target group → listener rule → load balancer). `−` closes it again and hides everything that was only reachable through it. The tab is amber or red when something behind it is degraded or failing.
- A node reached by two open routes is shown once and stays while either route is open. The tab at its bottom left opens the other routes into it.
- A hop shows 24 nodes at a time, the worst state first, with a "+ N more" card for the rest.
- Clicking an issue path, a search result, or "Trace →" in a table shows exactly that route and nothing else. Double-clicking a card opens one route from it to the edge.
- "Collapse all" returns to the namespaces. "K8s config", "Placement", and "AWS edge" switch whole layers on and off.

Links are drawn only from what the API returned. A link without evidence is dotted and labelled, and an object nothing leads to (a Service that selects no pods) sits under its namespace without a link.

The whole chain stays in memory as the model (`src/topology.zig`); `src/chain_view.zig` keeps what is open and lays out only that.

## App icon

The default icon is the Gada prompt: a shell prompt whose cursor is Kuber's mace, with a seven-sided head. Settings offers nine more. The choice changes the picture in the rail and the Dock icon and is kept for the next launch. macOS shows a chosen icon while Kuberdev is running; Finder, and the Dock when the app is not running, show the default.

All ten are in [`resources/logos/`](resources/logos/): the SVG drawings, PNG copies at 1024, 512, 256, 128, 64, and 32 pixels in `png/`, and `index.html` to see them side by side. They use only the app's own colors. `python3 resources/logos/make.py` redraws every copy, including the ones built into the app.

## Session log

Every launch writes `~/Library/Logs/Kuberdev/kuberdev.log`, and the nine launches before it are kept beside it. It records what was loaded and how long it took, page changes, frame timings per page, and any crash trace. Open the folder from Settings or the rail footer.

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
zig build test-topology
zig build test-terminal
zig build run
```

`zig build load-report` loads one Kubernetes context read-only and prints counts, issues, and timings.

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

- `dist/macos-aarch64/Kuberdev.app`
- `dist/macos-aarch64/Kuberdev-0.8.1-arm64.dmg`

The default package is ad-hoc signed for local use. Public distribution requires a Developer ID Application certificate and Apple notarization credentials:

```bash
KUBERDEV_RELEASE=1 make dmg
```

Do not commit AWS access keys, kubeconfig contents, signing certificates, or notarization passwords.

## Design direction review

Seven design-system directions and a remapped clickable product prototype are available in [`design-options/`](design-options/README.md). Open [`design-options/remapped-ui/index.html`](design-options/remapped-ui/index.html) to review the proposed sidebar, resource-to-topology routing, AWS flow, cluster management, and terminal behavior. The production UI should not be redesigned again until this flow is approved and its functional acceptance checklist is applied.
