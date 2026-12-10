# Mandatory feature contract: Topology and multi-cluster

These requirements apply to every selected Goldfish design direction. Topology is not optional, and the Clusters page must support adding sources rather than only displaying contexts that already exist.

## Topology

### Scope

Goldfish must build an operator-readable relationship graph from inventory it already obtains through `kubectl` and AWS CLI.

Minimum path:

```text
Route 53 hosted zone / record
→ ALB or NLB
→ Listener and listener rule
→ Target group and target health
→ Kubernetes Ingress
→ Service
→ backing Pods
→ workload owner
→ Kubernetes Nodes
→ AWS VPC and Subnets
```

A path may be partial when RBAC or IAM denies a resource. Missing permissions must appear as an explicit broken or unknown edge rather than silently removing the route.

### Interaction

- Topology is a permanent navigation destination.
- Default view shows one selected cluster and one request or deployment path.
- A resource explorer filters and reveals nodes without rebuilding the whole graph.
- Selecting a node opens a persistent inspector with identity, health, routing, ownership, and actions.
- Every edge has a relationship label such as `routes to`, `selects`, `targets`, `runs on`, or `belongs to`.
- Repeated Pods may collapse into a group; the inspector exposes individual members.
- Every graph resource remains available through the corresponding table.
- The graph supports fit-to-view, zoom, pan, keyboard traversal, and reset.
- Port-forward commands are available from selected Service nodes.

### Matching rules

- Normalize DNS hostnames case-insensitively and trim trailing dots.
- Match Service selectors against Pod labels.
- Walk Pod owner references to workload owners.
- Match load-balancer ARNs to listeners, target groups, and rules.
- Match target groups to target health and Kubernetes endpoints when target type allows it.
- Match Nodes through provider IDs where available.
- Never invent an edge when identity is ambiguous; show candidate or unresolved state.

## Multi-cluster

### Safe source model

Goldfish stores references to kubeconfig sources, not copied credentials.

Supported add methods:

1. Import one or more kubeconfig files with the native macOS file picker.
2. Scan `~/.kube/config` and the paths in `$KUBECONFIG`.
3. Discover EKS clusters using an existing AWS CLI profile, with an explicit preview before any kubeconfig change.

Goldfish must not ask users to paste raw bearer tokens, client keys, or cloud access keys.

### Import behavior

- Parse and validate contexts through the resolved `kubectl` executable.
- Preview context name, cluster name, API server, user or auth source, namespace, and source path.
- Detect duplicate context names and require an explicit resolution.
- Keep source kubeconfig files unchanged by default.
- Persist only approved source paths and display metadata in Goldfish Application Support.
- Removing a source removes the Goldfish reference only; it does not delete the source file.
- File paths and error output must never expose kubeconfig credential values.

### Cluster Manager

The Clusters page must show:

- reachability and authentication state;
- user-defined display name;
- context and cluster name;
- API server;
- source type and source path;
- last successful check;
- active context;
- per-cluster actions for open, rename display label, refresh, reveal source, and remove reference.

### Runtime behavior

- Context switching must not mutate the user's global current context.
- Existing terminal tabs keep their original context; switching opens or selects a tab for the new context.
- Inventory refreshes are isolated per cluster and cancellable.
- One cluster failure must not block other configured clusters.
- Goldfish remembers the last active cluster.
- Cluster-specific filters, selected resources, and terminal tabs remain scoped to that cluster.

## Multi-cluster topology

- Topology is scoped to one cluster by default.
- Compare mode may align the same path across selected clusters.
- Compare mode must cap the initial selection to avoid an unreadable graph.
- Unreachable or unauthenticated clusters remain visible with an explicit state.
- Cross-cluster edges are shown only when backed by concrete shared infrastructure, DNS, or routing evidence.

## Implementation order

1. Kubeconfig source registry and persistence.
2. Native Add Cluster file flow and context preview.
3. Per-cluster inventory state and isolated refresh.
4. Topology projection model with deterministic tests.
5. Harbor Inspector shell and topology page.
6. Multi-cluster topology compare mode.
7. EKS discovery as an optional source method.

## Required tests

- Import multiple kubeconfig files without modifying them.
- Duplicate context-name conflict handling.
- Persistence and removal of source references.
- Context-specific kubectl arguments and terminal behavior.
- Cancellation and partial failure across multiple clusters.
- Service-to-Pod, Pod-to-owner, Ingress-to-load-balancer, listener-to-target-group, target-health, Node provider, and VPC/Subnet topology edges.
- Missing RBAC/IAM resources generate unresolved states rather than false edges.
- Secret values and kubeconfig credential values never enter topology labels, logs, or saved registry data.
