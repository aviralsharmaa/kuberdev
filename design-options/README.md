# Goldfish design directions

## Signal Graphite prototype (latest)

Direction 08 replaces the navy, orange, and teal palette with warm graphite, where color only ever means state: phosphor lime for live and selected, sodium amber for degraded, and signal red for failing. Topology is now a chain from namespace to the internet edge on a freepad canvas: drag nodes, pan, zoom, shrink any node to its type icon and expand it back, trace issue paths, and click any link to see its evidence.

```bash
open design-options/futuristic-ui/index.html
```

- [Open Signal Graphite prototype](futuristic-ui/index.html)
- [Design notes, chain contract, and interactions](futuristic-ui/NOTES.md)
- [Tokens](tokens/08-signal-graphite.json)

## Remapped interactive product flow

Open the new clickable shell prototype:

```bash
open design-options/remapped-ui/index.html
```

The prototype demonstrates the complete sidebar, subsections, Overview, authoritative Resource Management, resource-to-Topology routing, sequence flow, AWS ownership, Cluster Manager, Add Cluster dialog, global search, context switching, and terminal drawer.

- [Open remapped prototype](remapped-ui/index.html)
- [Read information architecture](remapped-ui/INFORMATION-ARCHITECTURE.md)

## Interactive direction review

Open [`index.html`](index.html) directly in a browser. It works without a server or network connection:

```bash
open design-options/index.html
```

The page provides full-size comparison, browser-local selection, Overview/system-board inspection, zoom controls, token links, and the functional acceptance summary.

These are selection artifacts only. The production UI is not switched until one direction is approved.

## Optimized round

The second round deliberately removes generic dashboard-card patterns. It uses desktop application structures: master/detail panes, compact status strips, aligned tables, command navigation, resource explorers, and persistent inspectors.

![Optimized directions](00-optimized-directions.png)

### 05 · Harbor Inspector — recommended

A native master/detail shell with one primary table, compact status summary, persistent inspector, and a subordinate terminal drawer.

- Best for: reliable daily Kubernetes and AWS operations
- Why it is optimized: stable geometry, minimal page jumping, high usable density
- Navigation: conventional sidebar and toolbar
- Details: persistent inspector driven by row selection
- Terminal: collapsed status strip plus resizable drawer
- Trade-off: topology is a secondary view rather than the home screen

[Full screen](05-harbor-inspector-overview.png) · [System board](05-harbor-inspector-system.png) · [Tokens](tokens/05-harbor-inspector.json)

![Harbor Inspector](05-harbor-inspector-overview.png)

### 06 · Command Deck

A keyboard-centered shell with a global command bar, domain rail, contextual source list, inline attention queue, and compact resource tables.

- Best for: operators who navigate by search and keyboard
- Why it is optimized: every resource and action is reachable through one command surface
- Navigation: icon rail, contextual list, and `⌘K`
- Details: on demand rather than permanently visible
- Trade-off: keyboard model needs deliberate shortcut and focus design

[Full screen](06-command-deck-overview.png) · [System board](06-command-deck-system.png) · [Tokens](tokens/06-command-deck.json)

![Command Deck](06-command-deck-overview.png)

### 07 · Topology Map

A relationship-first explorer linking Route 53, load balancers, Ingresses, Services, Pods, target groups, Nodes, subnets, and VPCs.

- Best for: understanding deployment paths and AWS/Kubernetes relationships
- Why it is optimized: Goldfish’s unique infrastructure context becomes visible directly
- Navigation: resource explorer, graph canvas, persistent inspector
- Details: selection-driven inspector with table fallback
- Trade-off: graph layout cannot replace high-density inventory tables

[Full screen](07-topology-map-overview.png) · [System board](07-topology-map-system.png) · [Tokens](tokens/07-topology-map.json)

![Topology Map](07-topology-map-overview.png)

## Recommendation

Choose **05 Harbor Inspector** as the application shell. Add **07 Topology Map** later as one view inside Harbor. This combination gives Goldfish:

- a stable, non-generic desktop structure;
- efficient inventory scanning;
- persistent contextual details;
- native table and keyboard behavior;
- a distinctive Kubernetes-to-AWS topology capability;
- a terminal that remains available without dominating every page.

## Mandatory features in the selected shell

Topology and adding clusters are fixed product requirements. They are not separate visual options.

- [Mandatory feature contract](MANDATORY-FEATURES.md)
- [Functional acceptance checklist](FUNCTIONAL-ACCEPTANCE.md)

### Cluster Manager

The selected shell includes a first-class Cluster Manager with reachability, auth state, source, context, API server, last check, and an **Add Cluster** action.

![Multi-cluster manager](08-multi-cluster-manager.png)

### Safe Add Cluster flow

Goldfish imports kubeconfig sources through a native picker, validates and previews contexts, resolves duplicate names, and keeps the original source files unchanged. Goldfish stores source paths and display metadata only.

![Add Cluster flow](09-add-cluster-flow.png)

### Multi-cluster topology

Topology is scoped to one cluster by default. Compare mode aligns the same request or deployment path across a bounded set of clusters and keeps auth failures visible.

![Multi-cluster topology](10-multi-cluster-topology.png)

## Earlier exploratory round

The first four concepts remain available for comparison, but they rely more heavily on dashboard composition.

![Earlier directions](00-all-directions.png)

| Direction | Primary quality | Main limitation |
|---|---|---|
| 01 Sonar Native | Calm medium-density dashboard | Still metric-card led |
| 02 Reef Cards | Strong Goldfish brand and guidance | Low information density |
| 03 Abyss Ops | Maximum incident density | Visually severe and difficult to learn |
| 04 Tide Light | Clear native-light review mode | Weak terminal and incident integration |

- [01 Sonar Overview](01-sonar-native-overview.png) · [System](01-sonar-native-system.png) · [Tokens](tokens/01-sonar-native.json)
- [02 Reef Overview](02-reef-cards-overview.png) · [System](02-reef-cards-system.png) · [Tokens](tokens/02-reef-cards.json)
- [03 Abyss Overview](03-abyss-ops-overview.png) · [System](03-abyss-ops-system.png) · [Tokens](tokens/03-abyss-ops.json)
- [04 Tide Overview](04-tide-light-overview.png) · [System](04-tide-light-system.png) · [Tokens](tokens/04-tide-light.json)

## Decision matrix

| Direction | Data efficiency | Learnability | Distinctive value | Incident work | Native desktop structure |
|---|---:|---:|---:|---:|---:|
| 05 Harbor Inspector | 5/5 | 5/5 | 4/5 | 4/5 | 5/5 |
| 06 Command Deck | 5/5 | 3/5 | 4/5 | 5/5 | 4/5 |
| 07 Topology Map | 3/5 | 4/5 | 5/5 | 4/5 | 4/5 |
| 01 Sonar Native | 4/5 | 4/5 | 3/5 | 4/5 | 4/5 |
| 02 Reef Cards | 3/5 | 5/5 | 4/5 | 3/5 | 3/5 |
| 03 Abyss Ops | 5/5 | 2/5 | 3/5 | 5/5 | 3/5 |
| 04 Tide Light | 3/5 | 5/5 | 3/5 | 2/5 | 4/5 |

## Required functional proof

The selected direction must pass [`FUNCTIONAL-ACCEPTANCE.md`](FUNCTIONAL-ACCEPTANCE.md). A visual redesign is not considered complete while navigation, filtering, row details, context switching, Kubernetes/AWS loading, terminal tabs, resize behavior, or packaging are broken.

## Selection format

Reply with one option number:

- `05 Harbor Inspector` — recommended
- `06 Command Deck`
- `07 Topology Map`
- or one of the earlier `01`–`04` directions

After selection, implementation should land shared tokens and shell geometry first, then one vertical functional slice before the remaining pages. Screenshot parity and interaction checks should gate each stage.
