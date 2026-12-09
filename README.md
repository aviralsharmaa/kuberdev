# Cluster

Cluster is a new, native macOS application for inspecting Kubernetes clusters and the AWS infrastructure connected to them.

It is written from scratch in Swift and SwiftUI. It does not use Headlamp, Electron, React, a browser renderer, or a hosted website.

## Current capabilities

- Automatically discovers `kubectl`, AWS CLI, kubeconfig auth helpers, and Homebrew tools when launched from Finder
- Reads real kubeconfig contexts through the resolved `kubectl` executable
- Shows Kubernetes resources in native tabs for Pods, Nodes, Namespaces, Network, ConfigMaps, Secrets, Events, Storage, Autoscaling, and Workloads
- Adds namespace filters to namespaced operational tabs and keeps Workloads last
- Includes Deployments, StatefulSets, DaemonSets, ReplicaSets, Jobs, and CronJobs in Workloads
- Shows selectable rows with a concise operational context panel and explains what Nodes and Services do
- Reads Secret metadata only; Cluster never loads or displays secret values
- Shows live Pod and Node CPU/memory, requests, limits, OOMKills, restarts, and clickable >75% resource alerts
- Clicking a resource issue routes to the affected Pod or Node and opens its context
- Resource context panels stay hidden until a row is selected and include a close button
- Explains and lists HPA and VPA resources
- Adds overview donut charts for readiness, CPU, and memory
- Opens a vertically resizable VS Code-style terminal drawer inside Cluster with left-aligned streamed output, arbitrary shell or kubectl commands, Tab completion, multiple terminal tabs, clear/stop controls, and macOS administrator prompts for `sudo`
- Generates an exact copyable `kubectl port-forward` command for every Service using the selected context, namespace, name, and first exposed port
- Lists Services and Ingresses with external endpoints
- Reads existing AWS profiles without storing access keys
- Shows AWS tabs for ALB/NLB, Listeners, Listener Rules, Target Groups, Target Health, ACM, VPCs, Subnets, Security Groups, WAF, and Route 53
- Correlates Kubernetes Ingress hostnames with AWS load balancer DNS names
- Uses a neutral, high-contrast native dark interface
- Packages as `Cluster.app` inside an Apple Silicon DMG

Cluster is read-only in this release. It uses the same kubeconfig RBAC and AWS profile permissions that the user already has. The working proof-of-concept contract is documented in [POC.md](./POC.md) so future updates can extend it without losing the baseline behavior.

## Native architecture

```text
SwiftUI macOS application
├── AppModel
├── Kubernetes inventory
│   └── kubectl subprocesses without a shell
├── AWS inventory
│   └── AWS CLI subprocesses without a shell
└── Native SwiftUI views and tables
```

There is no local HTTP server and no web application. External commands are launched with argument arrays rather than shell strings, which prevents command injection through context or profile names. The macOS bundle identifier is `com.aviral.cluster`.

Finder-launched apps receive a restricted `PATH`. Cluster repairs this automatically by constructing a trusted executable search path that covers its own managed tools, Homebrew, `/usr/local/bin`, Docker Desktop, Rancher Desktop, OrbStack, MacPorts, and standard system locations. It rechecks whenever the application becomes active.

## Requirements

- macOS 14 or newer on Apple Silicon
- Swift 6.2 or newer for source builds
- `kubectl` configured with at least one context
- Metrics Server for live CPU and memory columns (requests, limits, OOMKills, and restarts still work without it)
- AWS CLI v2 and an authenticated profile for AWS inventory

## Development

```bash
swift build
make test
swift run Cluster
```

## Build the native application

```bash
make app
```

Output:

```text
dist/Cluster.app
```

## Build the DMG

```bash
make dmg
```

Output:

```text
dist/Cluster-0.7.0-arm64.dmg
```

The default build is ad-hoc signed for local development. Public distribution requires a **Developer ID Application** certificate and Apple notarization credentials:

```bash
CLUSTER_RELEASE=1 make dmg
```

Check release readiness:

```bash
make signing-status
```

Do not add AWS access keys, kubeconfig contents, signing certificates, or notarization passwords to this repository.
