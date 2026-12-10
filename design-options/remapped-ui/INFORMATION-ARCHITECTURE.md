# Goldfish remapped information architecture

This map prevents duplicate screens by assigning one owner to each kind of information.

## Sidebar

### Workspace

1. **Overview**
   - Environment status
   - Cross-domain issue queue
   - Recent changes
   - Compact health summary
   - Links into Resources, Topology, AWS, and Clusters
   - No full inventory tables

### Operations

2. **Resource Management**
   - Workloads
   - Pods
   - Nodes
   - Network
   - Configuration
   - Storage
   - Autoscaling
   - Events

   This is the authoritative Kubernetes inventory. Clicking any row routes to Topology with the resource, cluster, namespace, and issue context selected.

3. **Topology**
   - Flow Explorer
   - Issue Paths
   - Dependency Map
   - Compare Clusters

   This is the diagnostic owner. It shows sequence, containment, health, unresolved edges, and a persistent inspector. It does not duplicate complete inventory tables.

### Cloud

4. **AWS**
   - Cloud Overview
   - Load Balancing
   - Network
   - Security
   - DNS & Certificates

   This is the authoritative AWS inventory. “Trace in Topology” sends the selected AWS resource to Topology.

### Fleet

5. **Clusters**
   - Cluster Manager
   - Sources
   - Health

   This owns kubeconfig import, source paths, context conflicts, reachability, authentication status, and cluster switching.

### Tools

6. **Terminal**
   - Global resizable drawer
   - Context-specific tabs

7. **Settings**
   - Tool paths
   - Security boundaries
   - Appearance
   - About

## Routing contract

```text
Overview issue
  → Topology / Issue Paths / selected issue

Resource Management row
  → Topology / Flow Explorer / selected resource

AWS row “Trace in Topology”
  → Topology / Flow Explorer / selected AWS resource

Topology node “Open inventory”
  → Resource Management or AWS / authoritative row

Cluster Manager row
  → switch active cluster and restore that cluster’s page state
```

## Sequence-flow model

Namespace is a scope, not a network hop. The incoming request path is:

```text
Route 53 record
→ WAF Web ACL when associated
→ ALB/NLB
→ Listener
→ Listener rule
→ Target group
→ Kubernetes Ingress
→ Service
→ EndpointSlice
→ Pod group / individual Pods
→ workload owner
→ Node
→ Subnet / VPC / Security Groups
```

Goldfish displays only evidence-backed edges. Missing RBAC or IAM data becomes an unresolved edge.

## No-duplication rules

- Overview summarizes; it never becomes another resource inventory.
- Resource Management owns Kubernetes lists, filters, and bulk metadata.
- Topology owns relationships, issue paths, and diagnosis.
- AWS owns AWS lists and cloud-specific details.
- Clusters owns sources and connectivity.
- Inspectors may summarize another section’s resource, but always provide “Open inventory” to reach the authoritative page.
- Resource detail data is modeled once and projected into tables, inspectors, topology nodes, and issue rows.

## First implementation slice

1. New sidebar and route state.
2. Resource Management / Pods table.
3. Row click routes to Topology.
4. Topology flow for one Pod including Service, Ingress, load balancer, workload, Node, and VPC context.
5. Inspector node selection and “Open inventory” reverse route.
6. Screenshot and interaction tests at 1360×860 and 1080×700.

Only after this slice passes should the remaining resources, AWS sections, multi-cluster compare, and terminal polish be migrated.
