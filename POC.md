# Cluster POC baseline

This document defines the working proof-of-concept that future Cluster updates must preserve.

## Product boundary

- Native macOS application written in Swift and SwiftUI
- No Electron, browser renderer, website, or local HTTP server
- Apple Silicon application and DMG with bundle ID `com.aviral.cluster`
- Automatic Finder-safe discovery of Homebrew, Docker Desktop, Rancher Desktop, OrbStack, MacPorts, and app-managed tools
- Neutral dark appearance by default
- Read-only Kubernetes and AWS access

## Kubernetes POC

Cluster uses `kubectl` without invoking a shell. It inherits the user's kubeconfig authentication plugins and Kubernetes RBAC permissions.

Implemented:

- Discover kubeconfig contexts and current context
- Recheck tool locations and cluster/profile inventory automatically whenever the app becomes active
- Switch contexts from the native toolbar
- Read Kubernetes server version
- Count ready Nodes, running Pods, Namespaces, controllers, and warning Events
- List Deployments, StatefulSets, DaemonSets, ReplicaSets, Jobs, and CronJobs
- Calculate controller readiness and degraded status
- List Pods, Nodes, Namespaces, Services, Ingresses, and ConfigMaps
- List Secret metadata without loading secret values into Cluster
- Display Service ports and external load-balancer or Ingress hostnames
- Continue showing partial inventory when one API is blocked by RBAC

## AWS POC

Cluster uses AWS CLI without invoking a shell. It relies on existing AWS profiles and IAM Identity Center sessions and never asks for access keys.

Implemented:

- Discover configured AWS profiles
- Resolve the selected profile's default region
- Call STS `GetCallerIdentity`
- List ELBv2 load balancers with DNS, scheme, type, state, VPC, and Availability Zones
- List target groups with protocol, port, target type, VPC, and health-check configuration
- List ACM certificates with domain, status, usage, and expiry
- List VPCs, Subnets, and Security Groups with core networking context
- Match Kubernetes Ingress status hostnames to AWS load-balancer DNS names
- Display partial inventory when one read permission is unavailable

## Security POC

- External tools receive argument arrays, not shell command strings
- Context names, profile names, regions, and terminal commands are never interpolated into shell code
- Embedded terminal commands run locally with streamed stdout/stderr; write verbs require confirmation
- Command output is bounded to 32 MiB
- Commands have timeouts
- Temporary output files use a private directory and are deleted after parsing
- Kubernetes and AWS command output is not logged
- The app performs no Kubernetes or AWS mutations

## Native UI POC

- Native `NavigationSplitView` sidebar
- Overview metric cards and access diagnostics
- Native tabs for Pods, Nodes, Namespaces, Network, ConfigMaps, Secrets, Events, Storage, Autoscaling, and Workloads
- Namespace filters on namespaced resource tabs
- Native resource-usage section with Pod and Node CPU/memory, requests, limits, OOMKills, and restarts
- Donut charts and clickable progress alerts when configured resource ceilings exceed 75%
- Resource issue clicks navigate to the affected Pod or Node
- Context drawers stay hidden until selection and provide an explicit close control
- HPA and VPA context with beginner-focused guidance
- Toolbar-controlled, vertically resizable embedded terminal drawer with left-aligned streamed output, multiple tabs, Tab completion, arbitrary shell commands, kubectl context injection, stop/clear controls, macOS administrator prompts for `sudo`, and explicit mutation confirmation
- Exact copyable Service port-forward commands in Kubernetes Network tables and context panels
- Native AWS tabs for ALB/NLB, Target Groups, ACM, VPCs, Subnets, and Security Groups
- Selectable rows with concise resource context panels
- Search for Kubernetes and AWS resource tables
- Tool and security status in Settings
- Minimum window size of 1080 × 700

## Build and verification POC

```bash
swift build
make test
make app
make dmg
make verify
```

The DMG verifier checks:

- Bundle ID and version
- ARM64 Mach-O executable
- SwiftUI linkage
- Absence of Electron and web-runtime files
- Native executable smoke test
- Code signature validity
- DMG checksum and Applications shortcut

## Planned extensions

The protocol boundaries `KubernetesProviding` and `AWSProviding` allow future versions to replace CLI adapters with direct SDK clients without rewriting the SwiftUI views.

Recommended next slices:

1. ALB listeners, listener rules, target health, and attached ACM certificate details
2. Route 53, WAFv2, VPC subnet, and security-group details
3. Resource graph from DNS to ALB to Ingress to Service to Pod to EC2 Node
4. Saved filters and multi-account inventory
5. Developer ID signing, notarization, and automatic updates
