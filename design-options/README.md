# Goldfish design directions

## Interactive review

Open [`index.html`](index.html) directly in a browser. It works without a server or network connection:

```bash
open design-options/index.html
```

The page provides full-size comparison, option selection stored in the browser, an Overview/system-board viewer, zoom controls, token links, and the functional acceptance summary.

These artifacts redesign the same Goldfish product and data model in four distinct ways. They are selection artifacts only. The production UI is not switched to any option until one direction is approved.

## Start here

![All directions](00-all-directions.png)

Each direction includes:

- a full Overview screen showing layout, density, navigation, cards, tables, alerts, and terminal treatment;
- a design-system board showing principles, semantic colors, typography, spacing, shape, controls, status pills, and a representative resource row;
- machine-readable design tokens under [`tokens/`](tokens/).

## Options

### 01 · Sonar Native

**Best default for Goldfish.** A calm, medium-density macOS operations workspace. It keeps the interface native and readable while fitting useful operational context above the fold.

- Best for: daily Kubernetes and AWS operations
- Density: medium
- Navigation: stable sidebar and compact toolbar
- Details: progressive disclosure
- Trade-off: less visually distinctive than Reef Cards

[Full Overview](01-sonar-native-overview.png) · [Design system](01-sonar-native-system.png) · [Tokens](tokens/01-sonar-native.json)

![Sonar Native Overview](01-sonar-native-overview.png)

### 02 · Reef Cards

A branded, approachable interface that explains infrastructure as connected stories. It uses larger cards, friendlier language, and more prominent Goldfish identity.

- Best for: mixed-experience teams and demos
- Density: medium-low
- Navigation: branded sidebar and friendly hero
- Details: explanatory cards and guided actions
- Trade-off: fewer rows visible at once

[Full Overview](02-reef-cards-overview.png) · [Design system](02-reef-cards-system.png) · [Tokens](tokens/02-reef-cards.json)

![Reef Cards Overview](02-reef-cards-overview.png)

### 03 · Abyss Ops

A dense, terminal-first operations console. It prioritizes keyboard control, event streams, tables, and maximum information density.

- Best for: expert operators and incident response
- Density: high
- Navigation: compact sidebar and command bar
- Details: inline, table-first, event-driven
- Trade-off: highest learning curve and least forgiving layout

[Full Overview](03-abyss-ops-overview.png) · [Design system](03-abyss-ops-system.png) · [Tokens](tokens/03-abyss-ops.json)

![Abyss Ops Overview](03-abyss-ops-overview.png)

### 04 · Tide Light

A spacious light appearance with strong scanability and low visual noise. It is suited to reports, reviews, and users who prefer a conventional native-light desktop product.

- Best for: executive review, accessibility, and daylight environments
- Density: low-medium
- Navigation: light sidebar and conventional toolbar
- Details: spacious cards and trend views
- Trade-off: terminal and incident workflows feel less integrated

[Full Overview](04-tide-light-overview.png) · [Design system](04-tide-light-system.png) · [Tokens](tokens/04-tide-light.json)

![Tide Light Overview](04-tide-light-overview.png)

## Decision matrix

| Direction | Operational density | Learnability | Goldfish identity | Incident response | Native macOS feel |
|---|---:|---:|---:|---:|---:|
| 01 Sonar Native | 4/5 | 4/5 | 3/5 | 4/5 | 5/5 |
| 02 Reef Cards | 3/5 | 5/5 | 5/5 | 3/5 | 4/5 |
| 03 Abyss Ops | 5/5 | 2/5 | 3/5 | 5/5 | 3/5 |
| 04 Tide Light | 3/5 | 5/5 | 3/5 | 2/5 | 5/5 |

## Recommendation

Choose **01 Sonar Native** unless Goldfish must optimize for one of these narrower goals:

- choose **02 Reef Cards** when onboarding and brand personality matter most;
- choose **03 Abyss Ops** when experienced operators and incidents dominate usage;
- choose **04 Tide Light** when light appearance and executive scanability matter most.

## Selection format

Reply with one option number:

- `01 Sonar Native`
- `02 Reef Cards`
- `03 Abyss Ops`
- `04 Tide Light`

After selection, implementation should first land shared tokens and shell layout, then Overview, Kubernetes tables/details, AWS tables/details, Resource Usage, terminal, empty/loading/error states, and finally screenshot parity checks.
