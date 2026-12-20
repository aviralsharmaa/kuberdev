# Kuberdev

![Kuberdev: Kubernetes and its AWS edge, one hop at a time](resources/screenshots/hero.png)

**Website:** [kuberdev.in](https://kuberdev.in) · **Download:** [latest release](https://github.com/aviralsharmaa/kuberdev/releases/latest)

Kuberdev is a native workspace for Kubernetes and its connected AWS infrastructure, on macOS and on Ubuntu 22.04 and 24.04. It is written entirely in Zig 0.17.1 and uses native controls and a native PTY: on a Mac an AppKit window with Metal rendering, on Linux a GTK 3 window.

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="resources/screenshots/01-chain.png" alt="The topology chain opens one hop at a time"></td>
    <td width="50%"><img src="resources/screenshots/02-route.png" alt="A request route from namespace to DNS in one line"></td>
  </tr>
  <tr>
    <td><img src="resources/screenshots/03-appearance.png" alt="Dark and light appearance"></td>
    <td><img src="resources/screenshots/04-overview.png" alt="The overview points at what is broken"></td>
  </tr>
  <tr>
    <td><img src="resources/screenshots/05-aws.png" alt="AWS target groups in the same window"></td>
    <td><img src="resources/screenshots/06-icons.png" alt="Ten app icons to choose from"></td>
  </tr>
</table>

Every picture shows a made-up cluster (`prod-use1`, an online shop on `acme.example`), never a real one. `./scripts/screenshots/make.sh` retakes them all: it runs the app headless against stand-in `kubectl` and `aws` commands that answer with the demo data. The plain window screenshots are in [`resources/screenshots/raw/`](resources/screenshots/raw/).

## Stack

- Zig 0.17.1
- myzig 0.1.28 pinned to commit `42908ee95fe8d17b62d9e39841d35716e5d3c2fb`
- AppKit and Metal native UI
- Vendored myzig terminal plugin with a PTY and checksum-pinned libghostty-vt
- `kubectl` for kubeconfig authentication, RBAC, exec, and port-forward behavior
- AWS CLI for existing profiles, IAM Identity Center sessions, and IAM permissions

The application and repository contain no Swift, SwiftUI, Electron, React, HTML, JavaScript, webview, WebKit, or JavaScriptCore application code.

## Features

- Signal Graphite interface in a dark and a light appearance, where color only ever means state; switch it in Settings (⌘, or the foot of the rail) and it is kept for the next launch
- Kubernetes Pods, Nodes, Namespaces, Network, ConfigMaps, Secret metadata, Events, Storage, Autoscaling, and Workloads
- Kubeconfig context switching, namespace filters, text search, clickable row context, and exact Service port-forward commands
- Live CPU and memory metrics, requests and limits, OOMKilled and restart alerts, owner context, Service-to-Pod mapping, HPA/VPA context, and donut charts
- AWS load balancers, listeners, listener rules, target groups, target health, ACM, VPCs, subnets, security groups, regional and CloudFront WAF, and Route 53
- A setup guide on first launch: it checks for kubectl and a kubeconfig, adds other kubeconfig files by path or with the file panel (paths only, never copied), walks through Teleport `tsh` sign-in, gives the commands that write a kubeconfig for EKS, GKE and AKS (or a template to fill in), and tours the sections. Reopen it from Settings
- Multi-cluster manager in Settings · Clusters: every context, the kubeconfig file it comes from, and ⌘1–⌘9 to switch
- Settings as a page: General (appearance, icon, updates, setup guide), Clusters, Environment (the tools found, the AWS profile and region, what Kuberdev may change, the session log) and Plugins
- Rail sections that fold to their heading, kept for the next launch; collapsed, the rail shows an icon per section with a red dot where something fails
- Text in every page and in the chain inspector selects and copies (⌘C); Copy writes an object, an issue or a table row out as text to paste into a chat or a ticket
- A style file: colors for both appearances, corner radius, border width, shadow, fonts and your own app icon from one text file (import as many as you like in Settings · General · Style and switch between them or back to the default, or `KUBERDEV_STYLE=<path>`). Start from [`resources/styles/example.conf`](resources/styles/example.conf)
- A terminal in the app's own colors, dark or light, following the appearance
- Slack plugin: an incoming webhook, a Send to Slack button on any issue, and optional alerts when a new failing issue appears
- SigNoz plugin: an object's logs and traces in SigNoz from the chain inspector, and its error logs over the last 15 minutes counted with an API key
- Mandatory Kubernetes-to-AWS topology: a chain from namespace to the internet edge that opens one hop at a time, with issue paths, an inspector, a table fallback, and bounded multi-cluster comparison
- Kubernetes Ingress-to-AWS load-balancer deployment links
- Issues that quote Kubernetes and AWS exactly: the reason and container, the exit code and what it means, the message, recent warning events, and each unhealthy target's health-check reason. Where the chain stops, the card says why
- Resizable bottom PTY terminal with multiple tabs, terminal-native Tab completion, stop/clear controls, and mutation confirmation; `sudo` does not run in it
- Finder-safe discovery of Homebrew, user, application-managed, Docker, OrbStack, Rancher Desktop, MacPorts, and system tool locations
- Ten app icons to choose from in Settings, each joining Lord Kuber, the developer, and the cluster; the Gada prompt is the default
- A session log for every launch, with page timings and crash traces and no tokens, Secret values, or credentials
- An update notice when a new version is out, with what changed and a one-click install
- One `.app` and DMG for Apple silicon and Intel Macs, with optional Developer ID signing and notarization

Kuberdev requests Kubernetes Secret metadata only. It never asks `kubectl` for Secret `data` or `stringData` fields. Secrets and ConfigMaps are both read as the API server's own table (name, type, key count, age), so their contents are never downloaded to this machine.

## The topology chain

The chain is never drawn whole. On a cluster with thousands of objects that would be both unreadable and slow, so the view shows only what has been opened:

- It starts as the namespaces alone. With one namespace picked in the filter, that namespace is already open.
- The `+N` tab on a card's right edge opens its next hop (namespace → workload → pod → service → endpoints → ingress → target group → listener rule → load balancer). `−` closes it again and hides everything that was only reachable through it. The tab is amber or red when something behind it is degraded or failing.
- A node reached by two open routes is shown once and stays while either route is open. The tab at its bottom left opens the other routes into it.
- A hop shows 24 nodes at a time, the worst state first, with a "+ N more" card for the rest.
- Clicking an issue path, a search result, or "Trace →" in a table shows exactly that route and nothing else. Double-clicking a card opens one route from it to the edge.
- "Collapse all" returns to the namespaces. "K8s config", "Placement", and "AWS edge" switch whole layers on and off.
- "Filter" narrows the chain to chosen namespaces and states (failing, degraded, healthy), with a search box over every choice; Return picks the first match. A card stays when it, or anything behind it, is in a chosen state, so the way to a failing pod is kept. A traced route shows whatever the filter says.
- "Stages" beside it lists every hop, namespace to subnet, with its objects and alerts; clicking one moves to what of that hop is open. The issue paths list starts closed; Show opens it.

Links are drawn only from what the API returned. A link without evidence is dotted and labelled, and an object nothing leads to (a Service that selects no pods) sits under its namespace without a link.

The whole chain stays in memory as the model (`src/topology.zig`); `src/chain_view.zig` keeps what is open and lays out only that.

## App icon

The default icon is the Gada prompt: a shell prompt whose cursor is Kuber's mace, with a seven-sided head. Settings offers nine more. The choice changes the picture in the rail and the Dock icon and is kept for the next launch. macOS shows a chosen icon while Kuberdev is running; Finder, and the Dock when the app is not running, show the default.

All ten are in [`resources/logos/`](resources/logos/): the SVG drawings, PNG copies at 1024, 512, 256, 128, 64, and 32 pixels in `png/`, and `index.html` to see them side by side. They use only the app's own colors. `python3 resources/logos/make.py` redraws every copy, including the ones built into the app.

## Updates

When it starts, and every six hours while it stays open, Kuberdev asks GitHub for the newest release. If there is one, it downloads the DMG in the background to `~/Library/Caches/Kuberdev` and checks its SHA-256. When the download is ready, a macOS notification and a notice show what changed, taken from [CHANGELOG.md](CHANGELOG.md). **Install and restart** (in either) checks the app's signature, replaces the app where it is, and starts it again, in a few seconds. Nothing is installed until you choose to. If any check fails, the installed app is left as it was.

- The only request goes to github.com, for a small text file. It carries the app's version and nothing about your clusters, accounts, or Mac.
- A download is accepted only from this repository's releases.
- An app that cannot replace itself (run from the disk image, or in a folder it may not write to) opens the release page instead.
- Settings has the switch for automatic updates and a button to check now. With it off, the notice still offers the update and downloads it when you choose Install.

## Session log

Every launch writes `~/Library/Logs/Kuberdev/kuberdev.log`, and the nine launches before it are kept beside it. It records what was loaded and how long it took, page changes, frame timings per page, and any crash trace. Open the folder from Settings · Environment.

## Plugins

Settings · Plugins turns them on. Both are off until you add an address.

- **Slack** posts through an [incoming webhook](https://docs.slack.dev/messaging/sending-messages-using-incoming-webhooks/). An issue in the chain gets a Send to Slack button. With alerts on, Kuberdev reloads the cluster every two minutes and posts failing issues that were not there before, at most one message a minute; the first load of a context only records what is failing.
- **SigNoz** takes your SigNoz address. Pods, workloads, namespaces and nodes open their logs in the Logs Explorer, matched on `k8s.namespace.name`, `k8s.pod.name`, `k8s.deployment.name` and `k8s.node.name`; workloads and Services open their traces by `service.name`. With an API key (a Viewer key is enough), the inspector counts the object's error logs over the last 15 minutes.

The webhook, address and key stay in `~/Library/Application Support/Kuberdev/plugins.tsv`, readable by you alone, and never reach the log. Requests go through `curl`, which reads them from a private file it deletes afterwards, never from its command line.

## Dashboards

Dashboards are files. A coding agent (Claude Code or any other) writes `<name>.dashboard.json` into a folder on your computer, and Kuberdev draws it from SigNoz data as soon as the file is saved. There is nothing to import and nothing to set up inside Kuberdev beyond the SigNoz address and key in Settings · Plugins.

| | |
|---|---|
| macOS | `~/Library/Application Support/Kuberdev/dashboards/` |
| Linux | `~/.config/kuberdev/dashboards/` |

- **Ask for one.** Dashboards, Ask Claude… copies a prompt that names the folder and tells the agent to read `AGENTS.md` and `DATA.md` there and to use the SigNoz MCP server to find the data. Both documents (and three working examples) are kept in the folder by Kuberdev; their source is in [`docs/dashboards/`](docs/dashboards/).
- **Nine widgets:** stat, time series, bar, table, status grid, gauge, heatmap, top list and text. A panel's query is a SigNoz v5 `query_range` body with `{{from}}`, `{{to}}`, `{{step}}`, `{{namespaces}}` and `{{context}}` filled in by Kuberdev. A declarative transform (`select`, `map`, `filter`, `group`, `sum`, `rate`, `compute`, `sort`, `top`, `unit`, `state`) turns the answer into rows. No code runs.
- **Header:** time range 15m to 7d, refresh off to 5m (never faster than 15 s, and only while the page is open), at most 4 requests at once and one per panel.
- **Errors are shown on the panel**, naming the step and what was found. A new or changed file shows a review (the live answer and the output of every step) with Keep and Disable.
- **Read only.** A dashboard cannot change a cluster or SigNoz, cannot run code and never sees the API key. SigNoz is reached over https (plain http only for localhost).

## Requirements

- A Mac with Apple silicon or an Intel processor, running macOS 13 (Ventura) or newer. Zig and the bundled terminal library both need macOS 13, so older versions cannot open the app.
- Or Ubuntu 22.04 or 24.04 with a desktop, on Intel/AMD (amd64) or ARM (arm64). The `.deb` brings GTK 3 with it.
- Zig 0.17.1 for source builds
- `kubectl` and a kubeconfig for Kubernetes inventory (the setup guide helps create or add one)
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

- `dist/macos/Kuberdev.app`
- `dist/macos/Kuberdev-<version>.dmg`

The app is built twice, for Apple silicon and for Intel, and the two are joined into one universal
app. The Intel build uses myzig with the patch in `vendor/patches/` (Intel Macs need a different
Objective-C call for methods that return a large struct); `scripts/build-app.sh` applies it.

## Linux

Each release carries `kuberdev_<version>_amd64.deb` and `kuberdev_<version>_arm64.deb` for Ubuntu
22.04 and 24.04:

```bash
sudo apt install ./kuberdev_<version>_amd64.deb
```

Kuberdev then opens from the app grid, or as `kuberdev`. It keeps its settings in
`~/.config/kuberdev` and its log in `~/.local/state/kuberdev/kuberdev.log`. When a new version is
out it says so and opens the release page; install the new `.deb` the same way.

To build the packages (needs `dpkg-deb`, so run it on Debian or Ubuntu) and try one:

```bash
./scripts/build-linux.sh            # dist/linux/kuberdev_<version>_{amd64,arm64}.deb
sudo apt install ./dist/linux/kuberdev_*_amd64.deb
./scripts/test-linux.sh             # uses it against the demo cluster on a virtual display
```

The app is built against glibc 2.35, Ubuntu 22.04's, so 24.04 runs the same file. GTK 3 is loaded
when the app starts, so the binary links nothing but libc.

## Release

Changes reach `main` through pull requests only, and releases are published from `main` by CI.
[CONTRIBUTING.md](CONTRIBUTING.md) has the steps; in short:

1. Each pull request adds a line to `changes/` for what people will notice.
2. CI (`.github/workflows/ci.yml`) builds, runs the four test suites, builds the DMG as a release
   would, and checks the changelog line. On Ubuntu 22.04 and 24.04, for both CPUs, it runs the
   same tests, builds the `.deb`, installs it with apt and uses it (`scripts/test-linux.sh`).
3. A release is a pull request with the output of `scripts/bump-version.py X.Y.Z`. Merging it runs
   `.github/workflows/release.yml`, which tests, builds the DMG with `scripts/build-release.sh`,
   and publishes the GitHub release with the DMG, its checksum, `update.txt` and notes taken from
   `CHANGELOG.md`, then the website. Installed copies learn about the release from `update.txt`.
   A Linux job then builds both `.deb` files, installs and uses one, and attaches them.

The default package is ad-hoc signed for local use. Public distribution requires a Developer ID Application certificate and Apple notarization credentials:

```bash
KUBERDEV_RELEASE=1 make dmg
```

Do not commit AWS access keys, kubeconfig contents, signing certificates, or notarization passwords.

## Design direction review

Seven design-system directions and a remapped clickable product prototype are available in [`design-options/`](design-options/README.md). Open [`design-options/remapped-ui/index.html`](design-options/remapped-ui/index.html) to review the proposed sidebar, resource-to-topology routing, AWS flow, cluster management, and terminal behavior. The production UI should not be redesigned again until this flow is approved and its functional acceptance checklist is applied.
