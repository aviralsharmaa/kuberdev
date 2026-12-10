# Kuberdev product baseline

This document defines the native Zig baseline that future Kuberdev changes must preserve.

## Product boundary

- Native arm64 macOS application written entirely in Zig
- AppKit window, Metal rendering, and native controls through pinned myzig
- No Swift, SwiftUI, Electron, browser renderer, website, local HTTP server, WebKit, or JavaScript runtime
- Bundle identifier `com.aviral.kuberdev`, product version `0.7.0`
- Native `.app` and DMG with an Applications shortcut
- Kuberdev navy-and-orange dark appearance and minimum window size 1080×700

## Kubernetes baseline

Kuberdev invokes a resolved `kubectl` executable with argument arrays for structured inventory. It inherits kubeconfig authentication, exec plugins, and RBAC.

Preserve:

- Finder-safe tool discovery and kubeconfig context switching
- Kubernetes server version and partial-access issue reporting
- Tabs in this order: Pods, Nodes, Namespaces, Network, ConfigMaps, Secrets, Events, Storage, Autoscaling, Workloads
- Namespace and case-insensitive text filters
- Pods, Nodes, Namespaces, Services, Ingresses, ConfigMaps, Secret metadata, Events, PVs, PVCs, StorageClasses, HPAs, VPAs, Deployments, StatefulSets, DaemonSets, ReplicaSets, Jobs, and CronJobs
- CPU and memory usage, requests and limits, OOMKilled state, restarts, Pod owner, and Service-to-Pod mapping
- Alerts at 75%, critical at 90%, with alert-to-resource navigation
- Exact copyable Service `kubectl port-forward` commands
- Secret metadata-only projection. Never request or retain Secret `data` or `stringData`
- Dashboard health donuts, degraded workload summary, deployment surface, and access issue banners

## Topology baseline

Topology is a mandatory Kuberdev feature, not an optional design direction.

Preserve:

- Permanent Topology navigation destination
- Evidence-backed Route 53 → load balancer → listener/rule → target group/health → Ingress → Service → Pod → workload → Node → VPC/Subnet paths
- Resource explorer, graph canvas, persistent inspector, and table fallback
- Labeled edges, explicit unresolved states, and no fabricated relationships
- Service-to-Pod, Pod ownership, normalized hostname, AWS ARN, target-health, and provider-ID matching
- Fit-to-view, pan, zoom, reset, keyboard traversal, and Service port-forward actions
- One-cluster default scope and bounded multi-cluster compare mode

## Multi-cluster baseline

- Add one or more kubeconfig sources through a native file picker
- Discover default and `$KUBECONFIG` sources
- Preview contexts and duplicate-name conflicts before adding
- Keep source files unchanged and persist source paths/display metadata only
- Never request pasted bearer tokens, client keys, or cloud access keys
- Cluster Manager shows reachability, auth state, display name, context, API server, source, and last check
- Per-cluster inventory, filters, selections, and terminal context remain isolated
- One cluster failure never blocks other configured clusters
- Removing a source removes the Kuberdev reference, not the source file
- Remember the last active cluster and preserve context-specific terminal tabs

## AWS baseline

Kuberdev invokes the resolved AWS CLI with profile, region, and `--no-cli-pager` argument arrays. It uses existing profiles and IAM Identity Center sessions and never requests or stores access keys.

Preserve:

- Profile discovery with `default` first and default-region resolution
- STS caller identity
- ALB/NLB/GWLB, listeners, listener rules, target groups, target health, and anomaly details
- ACM certificate summaries
- VPCs, subnets, and security groups
- Regional and CloudFront WAF web ACLs
- Route 53 hosted zones and record counts
- Partial-inventory issue reporting
- Case-insensitive text filtering and clickable resource details
- Normalized Kubernetes Ingress-to-AWS load-balancer hostname links

## Terminal baseline

- Embedded, vertically resizable native PTY rendered inside Kuberdev
- libghostty-vt runtime pinned by SHA-256
- Up to eight independent tabs with add, select, and close behavior
- Shell-native Tab completion and interactive programs
- Stop sends Ctrl-C; Clear sends Ctrl-L
- Finder-safe executable PATH and selected-context kubectl wrapper
- Mutating kubectl confirmation in PTY shells
- Protected launcher with fail-closed command classification
- `sudo` in the protected launcher uses the macOS administrator prompt
- Existing interactive tabs are not modified during context switches; a new selected shell opens for the new context

## Security baseline

- Structured Kubernetes and AWS calls never pass untrusted values through a shell
- Command output is bounded and commands have timeouts
- Inventory runs off the UI thread and supports prompt cancellation during shutdown
- Tool command output and credentials are not logged
- Mutating or unknown kubectl commands require confirmation
- App packaging rejects Swift, web-runtime files, SwiftUI, WebKit, and JavaScriptCore linkage

## Verification

```bash
zig build test
zig build test-core
zig build test-terminal
make dmg
make verify
```

The verifier checks bundle identity and version, arm64 architecture, AppKit and Metal linkage, absence of forbidden runtimes, libghostty-vt signing, native smoke mode, Finder-safe tool diagnostics, code signatures, the Applications shortcut, and DMG integrity.
