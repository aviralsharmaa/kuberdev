# Goldfish · Signal Graphite (direction 08)

Interactive design-review prototype. It is HTML only for review; the shipped app stays native Zig + AppKit/Metal.

```bash
open design-options/futuristic-ui/index.html
```

## Why this palette

The previous rounds used navy and slate surfaces with orange and teal accents, which reads as a generic AI dashboard. Signal Graphite follows one rule: **color means state, never decoration.**

- Chrome is warm graphite and bone. There are no gradients, glows, glass panels, rounded cards, or drop shadows (one exception: the lift shadow on a node while it is dragged).
- Only three signal colors exist: phosphor lime for live data, selection, and the primary action; sodium amber for degraded or above the 75% line; signal red for failing.
- The Goldfish orange appears only in the logo.
- Status uses shape as well as color, so it stays readable for color-blind users: hollow square nominal, triangle degraded, blinking filled square failing, dashed square unresolved.
- Type ships with macOS: SF Mono for labels and data, DIN Condensed for numerals and titles, SF Pro for body text.
- Focus and selection use HUD corner brackets and hairline rules (radius 0–2px).

| Token | Value | Use |
| --- | --- | --- |
| ink-0 / ink-1 / ink-2 / ink-3 | `#0B0B0A` `#111110` `#181816` `#201F1C` | canvas, panels, hover, pressed |
| rule / rule-2 / rule-3 | `#242320` `#34332E` `#4B4A43` | hairlines, strong lines, idle wires |
| bone / bone-2 / bone-3 / bone-4 | `#ECEAE1` `#B8B5AA` `#858277` `#5A5850` | text from primary to faint |
| signal (lime) | `#D6F53D` | live, selection, primary action, 75% marker |
| warn (sodium) | `#F4B740` | degraded, above 75% |
| crit (signal red) | `#FF4B3A` | failing, OOMKilled, unhealthy targets |
| brand | `#F59A45` | logo only |

Machine-readable tokens: [`../tokens/08-signal-graphite.json`](../tokens/08-signal-graphite.json).

## Topology chain contract

The chain reads from the namespace out to the internet edge. Every hop has a fixed column and number:

`01 Namespace → 02 Workload → 03 Pods → 04 Service → 05 EndpointSlice → 06 Ingress → 07 Target group → 08 Listener rule → 09 ALB → 10 Route 53`

Two lanes hang off the chain:

- **Attachments** (above): HPA, ConfigMap, Secret metadata, PVC, ACM certificate, WAF.
- **Placement** (below): Node → Subnet → VPC. The stage bar counts these as hops 11 and 12.

Rules:

- A link is drawn only when the API returned evidence for it, such as a selector match, ownerReference, EndpointSlice label, TargetGroupBinding, listener rule, or Route 53 alias. The evidence text appears on hover and in the inspector.
- Missing evidence is drawn dashed and labelled `NO EVIDENCE`, with a placeholder node (for example, service `cart-api`, which ingress `shop` references but which does not exist). Goldfish never infers a link.
- Link state: pod links take the pod's state, container links (namespace, workload) take the child's state, attachments take the attachment's state, and other links take the worse of their two ends. Failing links animate.
- An issue path highlights its hops, dims everything else, marks the root hop in the stage bar, and lists the sequence in the inspector with impact, next step, and read-only commands.

## Freepad interactions

| Input | Result |
| --- | --- |
| Drag a node | Moves it; wires follow live; the position is saved per cluster and namespace scope |
| Drag empty space, or scroll | Pans the canvas |
| ⌘/Ctrl + scroll, or pinch | Zooms around the pointer (20%–240%) |
| `F`, double-click empty space | Fit the visible chain |
| `0` · `+` · `−` | 100% · zoom in · zoom out |
| Click a node's `−` / `+`, or double-click the node | Shrinks it to an icon tile or expands it back to a card; saved per cluster and scope |
| Shrink all / Expand all | Turns every visible node into an icon tile, or back into cards |
| Arrow keys (Shift ×5) | Nudge the selected node by 8px |
| `Esc` | Clear the selection, then the issue trace |
| Click a wire | Shows the evidence behind that link |
| Stage bar segment | Fits that hop's nodes |
| Minimap click or drag | Moves the viewport |
| Re-chain | Animates every node back to the chain layout and clears saved positions |
| Layer toggles | K8s config, Placement, and AWS edge lanes; tracing reveals hidden lanes it needs |

Below 70% zoom the nodes switch to a far level of detail: larger titles, pod names shortened to their unique suffix, and state shown in the title color.

## Object icons

Every node carries a 16 × 16 line icon in its card, and the icon alone identifies it once the node is shrunk to a tile. The stage bar, inspector, link lists, and search results use the same icons. Icons take the node's state color.

| Object | Icon | Object | Icon |
| --- | --- | --- | --- |
| Namespace | dashed boundary with a label tab | Target group | target with crosshair |
| Deployment | circular rollout arrow around a replica | Listener rule | funnel (host and path conditions) |
| StatefulSet | three ordered, numbered replicas | ALB | balance scale |
| Pod | Kubernetes cube | Route 53 | globe |
| Service | one address fanning out to three pods | Node | chip with pins |
| EndpointSlice | address list with a hollow not-ready row | Subnet | CIDR block split into ranges |
| Ingress | arrow entering a gate | VPC | cloud boundary |
| HPA | replica with arrows pushing outward | ConfigMap | sliders |
| Secret | key | PVC | volume cylinder |
| ACM certificate | rosette with a check | WAF | shield with a brick wall |

The glyphs live in [`icons.js`](icons.js) as SVG paths, ready to port to CoreGraphics paths in the native app.

## Routing contract (no duplicated content)

- Overview is a summary only. Each signal traces into the chain.
- Resources and AWS own their inventories. Every row has **Trace →**, which opens the same object inside the chain.
- The namespace filter in the top bar is also the chain scope. If a traced object sits outside it, the scope widens to all namespaces and a toast says so.
- Deep links work for review: `#/topology/chain?focus=pod:payments/payments-api-7d9f-qq4c`, `?issue=oom`, or `?stage=tg`.
- Clusters stores kubeconfig paths and context names only. Add Cluster covers scan, picked file, and EKS discovery, with a preview step that resolves name conflicts (rename, skip, or replace the reference).
- The terminal drawer is global: up to 8 tabs, Tab completion, mutation confirmation, and sudo through the macOS administrator prompt.

## Native implementation notes

- Draw the canvas with Metal or CoreGraphics under one world transform (`translate`, then `scale`). Nodes are retained layers, and wires are cubic Béziers that leave the right edge, or the top or bottom edge when the vertical distance dominates.
- Hit-test nodes before wires, and give wires a 14pt hit stroke.
- Store layouts in `~/Library/Application Support/Goldfish/layouts/<cluster>/<scope>.json`.
- Load fonts by CoreText name: `DIN Condensed`, `SF Mono`.
- Layout constants: column 236pt, row 74pt, card 192 × 58pt, icon tile 64 × 58pt centered in its card slot, lane gap 84pt.

## Verified

A headless Brave run drove the prototype through the DevTools protocol and passed 56 checks with no JavaScript errors. The checks covered an icon on every node and a distinct icon per object kind, shrink and expand by button, double-click, and Shrink all, node drag with live wires and saved positions, background pan, wheel pan, ⌘-scroll zoom, fit, issue tracing, Re-chain, wire evidence, row-to-chain routing, all 10 resource tabs, all 5 AWS tabs, Compare clusters, the namespace scope, terminal Tab completion, mutation confirmation, sudo prompt, multiple tabs, the Add Cluster conflict flow, search, and non-EKS empty states.
