<!-- kuberdev-docs-rev: 2 -->
# Writing a Kuberdev dashboard (for coding agents)

You are a coding agent. A person asked you for a dashboard in **Kuberdev**, a desktop app for
Kubernetes and AWS. Kuberdev draws dashboards from SigNoz data. You do not need to open Kuberdev,
import anything or ask the person to click: **write a file into this folder and Kuberdev shows it
within a second or two.**

    macOS:  ~/Library/Application Support/Kuberdev/dashboards/
    Linux:  ~/.config/kuberdev/dashboards/

(A copy of this file inside that folder names the exact path on this computer in its second line.)

Read [DATA.md](DATA.md) next: it says how to find the data (use the SigNoz MCP server) and what
SigNoz answers. This file is the format of the dashboard file.

Kuberdev only **reads**. A dashboard cannot change a cluster or SigNoz, cannot run code, and cannot
see the SigNoz API key. Kuberdev adds the key itself when it asks SigNoz.

## 1. The file

* One dashboard per file, directly in the folder (no subfolders): `<name>.dashboard.json`.
* `<name>` uses letters, digits, `-`, `_` and `.`; no spaces; it does not start with a dot.
  Example: `payments-slo.dashboard.json`.
* UTF-8 JSON, at most 256 KB, at most 40 panels, at most 20 transform steps per panel.
* Write the file in one go, or to a temporary name and then rename it. Kuberdev re-reads the
  folder when it changes. Editing an existing file updates the dashboard in place.
* Never write other things into this folder, and do not edit or delete files you did not create.
  `AGENTS.md`, `DATA.md` and `examples/` are Kuberdev's own.

## 2. Schema `kuberdev-dashboard/1`

```json
{
  "schema": "kuberdev-dashboard/1",
  "title": "Payments SLO",
  "description": "One line, optional.",
  "range": "1h",
  "refresh": "30s",
  "panels": [ { ...panel... }, { ...panel... } ]
}
```

| Field | Required | Meaning |
|---|---|---|
| `schema` | yes | Exactly `kuberdev-dashboard/1`. |
| `title` | yes | 1 to 80 characters. Shown as the page title and in the sidebar. |
| `description` | no | A line under the title. |
| `range` | no | The time range when the dashboard opens: `15m`, `1h` (default), `6h`, `24h`, `7d`. The person can change it at the top of the page. |
| `refresh` | no | `off` (default), `15s`, `30s`, `1m`, `5m`. Nothing faster than 15 s is allowed. It runs only while the dashboard is on screen. |
| `panels` | yes | 1 to 40 panels. |

### A panel

```json
{
  "id": "errors-by-service",
  "title": "Errors by service",
  "grid": { "x": 8, "y": 2, "w": 4, "h": 4 },
  "query": { ...SigNoz v5 query_range body, see DATA.md... },
  "transform": [ { "op": "select", "path": "..." }, { "op": "map", "fields": { } } ],
  "widget": { "type": "bar", "label": "service", "value": "errors" }
}
```

| Field | Required | Meaning |
|---|---|---|
| `id` | no | A short name for you. Kuberdev does not need it. |
| `title` | yes | 1 to 80 characters. |
| `grid` | no | Where the panel sits (next section). Left out: panels flow left to right, 6 wide and 3 high. |
| `query` | yes, except for a `text` widget | The body of one SigNoz `POST /api/v5/query_range` call. See [DATA.md](DATA.md). |
| `transform` | no | Steps that turn SigNoz's answer into rows (section 5). Needed for every widget except `text`, because the answer is JSON until a `map` step makes rows of it. |
| `widget` | yes | How to draw the rows (section 4). |

Unknown fields are errors, on purpose: a misspelled field is shown on the panel with the list of
fields that are allowed.

## 3. The grid

The page is 12 columns wide. Each row of the grid is one band of panels.

* `x` is the column, 0 to 11. `w` is the width in columns, 1 to 12. `x + w` is at most 12.
* `y` is the row, `h` is the height in rows (1 to 8). One row is about 90 points tall.
* **Panels that start on the same `y` form one row and must have the same `h`.** The next row
  starts at `y + h`. Panels may not overlap: the later panel gets an error saying which one it hits.
* Give every panel a `grid` or none. Without one, panels flow left to right (6 wide, 3 high)
  and wrap.
* Sizes that look good: a `stat` or `gauge` is `w` 3 or 4, `h` 2. A `timeseries` is `w` 8, `h` 4.
  A `bar`, `toplist` or `statusgrid` is `w` 4 to 8, `h` 4. A `table` is `w` 12, `h` 4.

## 4. Widgets

All widgets read the **rows** the transform ends with. Fields named `value`, `label`, `x`... are
**column names** of those rows. Optional fields have defaults. The eleven widgets (nine
basic ones and two for diagnosis, section 4a), and the rows each one needs:

| `type` | Rows it needs | Required fields | Optional fields |
|---|---|---|---|
| `stat` | one row (the first is used) | `value` | `unit`, `sub`, `warn`, `crit`, `lower_is_worse`, `decimals`, `state` |
| `timeseries` | many rows: one per point | `x` (time in Unix ms), `y` (number) | `series` (a column that splits lines, at most 6 lines), `unit`, `threshold` (a dashed line) |
| `bar` | one row per bar | `label`, `value` | `unit`, `warn`, `crit`, `state`, `n` (most bars, default 10) |
| `table` | any rows | none | `columns` (a list of column names, in order), `n` (most rows, default 50), `state` |
| `statusgrid` | one row per cell | `label`, `value` | `state`, `warn`, `crit`, `unit`, `n` (default 48) |
| `gauge` | one row | `value` | `max` (default 100), `unit`, `warn`, `crit` |
| `heatmap` | one row per cell | `x` (time or bucket), `y` (bucket), `value` | `unit` |
| `toplist` | one row per item | `label`, `value` | `unit`, `n` (default 10), `warn`, `crit`, `state` |
| `text` | none: no `query` and no `transform` | `text` (static text, `\n` for a new line) | none |
| `verdict` | one row of numbers | none | `checks` (a list, see 4a) |
| `graph` | one row per node | `node` | `parent`, `state`, `sub`, `value`, `unit`, `health`, `edge`, `edge_state`, `edge_value`, `edge_unit`, `edge_warn`, `edge_crit`, `edge_lower_is_worse`, `n` (default 24) |

Any widget except `text` may also carry `hint`: one or two sentences on what to check when it looks
wrong. It is shown in the detail drawer (click on a bar, row, node or point).

Colors come from the app's theme. You never set a color. State is how a number turns amber or red:

* `warn` and `crit` on a widget color the value amber or red when it is **at or above** them. With
  `"lower_is_worse": true` they mean **at or below** (use that for a score like Apdex, where low
  is bad).
* `state` names a column holding `ok`, `warn` or `crit` per row (the `state` transform step makes
  one). It colors that row. Use it for `bar`, `table`, `statusgrid` and `toplist`.
* `unit` is text shown after the number. If the column already has a unit (from a `unit` step) you
  do not need it.

### 4a. Diagnosis widgets

**`verdict`** is a banner ("HEALTHY", "DEGRADED", "CRITICAL") with the failing checks under it,
worst first, each with its value, the rule it broke, `why` it matters and what to `check`. It reads
the first row of the table: one column of numbers per check. `checks` is a list of
`{ "label", "col", "warn", "crit", "lower_is_worse", "unit", "decimals", "why", "check" }`. A check
whose column is empty is "no data" (never green). Make the row with several queries in one panel,
a `select` of `data.data` and one `map` with a `results[queryName=NAME].data[0][0]?` per column.

**`graph`** draws nodes joined by arrows, left to right. `node` names the column with the node's
name, `parent` the column with its parent's name (empty: a root). `sub` and `value` are the
second and third line of the node. A node's color is its `state` column (`ok`, `warn`, `crit`) or the
worst of `health`: a list of `{ "col", "warn", "crit", "lower_is_worse" }` tested on the node's own
row. The arrow to a node shows `edge_value` (with `edge_unit`) and turns amber or red at `edge_warn`
and `edge_crit`. Hover a node or an arrow to light its neighbours; click for the detail.

A `heatmap` row is a cell: `x` is the column of the grid, `y` the row, `value` the intensity.
Make those rows from a time series of one metric split by a bucket label, with `map` and `each`.

## 5. The transform: from SigNoz's answer to rows

SigNoz answers with JSON. A `transform` is a list of **steps** that Kuberdev runs, in order, on that
JSON. There is no code: each step is data, and the list of steps is closed. If a step cannot work,
Kuberdev stops, draws nothing for the panel but an error that names the step number, the step and
what it found (the keys that exist, the columns that exist). Fix the file and save it: the panel
retries by itself.

The data is **JSON** at first and **rows** after a `map`. `select` works only on JSON. Every other
step works only on rows. A transform for a widget other than `text` therefore starts with `select`
(optional) then `map`, and ends with rows.

### Paths

A path walks the JSON.

* `data.data.results[0].rows` : keys with `.`, list items with `[0]`.
* `aggregations[*].series` : `[*]` means every item of the list; lists found that way are joined.
* `resources_string["k8s.pod.name"]` : a key that has dots in its name goes in `["..."]`.
* `.` alone is the item itself (use it when the item is already a number or a string).

### Expressions in `map`

Each column of a `map` is an expression, evaluated for every item (or every item of `each`):

* A path, relative to the item: `[0]`, `timestamp`, `data.body.message`.
* `label('service.name')` : the value of a SigNoz label on a series. SigNoz lists labels as
  `[{"key":{"name":"service.name"},"value":"payments-api"}, ...]`, which no path can reach.
* `sum(path)`, `avg(path)`, `min(path)`, `max(path)`, `first(path)`, `last(path)`, `count(path)` :
  over the list at `path` (use `[*]`: `sum(values[*].value)`).
* `'text'` in single quotes is a literal. A trailing `?` (`results[queryName=x].data[0][0]?`) says
  the value may be missing, as it is when a query matches nothing: the cell is then empty, not an error.
* A leading `$` means "the item the `each` list came from" instead of the inner item:
  `$label('service.name')`, `$resources_string.host`.

A value must be a number, a string, a boolean or null. An object or a list is an error ("not a
single value"): pick a field inside it, or aggregate it.

### The steps

Every step has `"op"`. These are all of them. Column names are the keys of `fields` of `map`
(and the columns the steps below create).

**`select`** `{ "op": "select", "path": "data.data.results[0].aggregations[0].series" }`
Keeps the part of the answer at `path`. Still JSON.

**`map`** makes rows. One row per item of the JSON list (an object counts as one item).
`{ "op": "map", "fields": { "service": "label('service.name')", "errors": "sum(values[*].value)" } }`
With `each` it makes one row per item of an inner list, which is how you turn a series into points:
`{ "op": "map", "each": "values", "fields": { "service": "$label('service.name')", "t": "timestamp", "v": "value" } }`
At most 5000 rows.

**`filter`** keeps the rows where a test is true.
`{ "op": "filter", "col": "errors", "is": ">", "value": 0 }`
`is` is one of `==`, `!=`, `>`, `>=`, `<`, `<=`, `contains`, `startswith`, `exists` (`exists`
takes no `value`). Numbers compare as numbers, text as text.

**`group`** groups rows by columns and aggregates the rest.
`{ "op": "group", "by": ["ns"], "agg": [ { "col": "v", "fn": "avg", "as": "cpu" }, { "col": "v", "fn": "count", "as": "points" } ] }`
`fn` is `sum`, `avg`, `min`, `max`, `count`, `first` or `last`. Output columns: the `by` columns,
then each `as` (default: the column's name). Groups keep the order in which they first appear.

**`sum`** is `group` for the common case. `{ "op": "sum", "col": "errors", "as": "total" }` gives
one row. Add `"by": ["service"]` to get one row per service.

**`rate`** divides a total by the time range: `{ "op": "rate", "col": "errors", "per": "min", "as": "errors_per_min" }`.
`per` is `min` or `sec`. Adds a column; its unit is `/min` or `/sec`.

**`compute`** adds a column from arithmetic on columns:
`{ "op": "compute", "as": "error_pct", "expr": "errors / total * 100" }`.
`+ - * /`, parentheses, numbers, column names, `min(a, b)`, `max(a, b)`, `abs(a)`, and the
variables `range_minutes` and `range_seconds`. A missing value, or a division by zero, gives an
empty value (shown as a dash), not an error.

**`sort`** `{ "op": "sort", "col": "errors", "order": "desc" }` (`asc` is the default). Empty values
go last. Equal rows keep their order.

**`top`** `{ "op": "top", "n": 10 }` keeps the first `n` rows (1 to 1000).

**`unit`** converts a column, or only names its unit:
`{ "op": "unit", "col": "p99", "from": "ns", "to": "ms" }` multiplies the numbers.
`{ "op": "unit", "col": "share", "to": "%" }` only labels them.
Convertible units: time `ns us ms s min h`; size `B KB MB GB KiB MiB GiB`; `ratio` to `%`
(a ratio of 0.25 becomes 25 %). Units of different kinds are an error.

**`join`** adds a column from a second list of the answer: for each row, the item whose `key`
(default `[0]`) equals the row's `on` column gives its `value` (default `[1]`). No match: empty.
`{ "op": "join", "path": "data.data.results[queryName=lag].data", "on": "pod", "as": "lag" }`
Use it to put several single-metric queries side by side as columns.

**`append`** adds rows from a second list: `{ "op": "append", "path": "data.data.results[queryName=users].data",
"fields": { "pod": "[0]", "from": "[1]", "kind": "'client'" } }`. The fields name columns the rows
already have; the others stay empty.

**`parent`** adds column `as` holding, for each row whose `where` column is not `is`, the `name` of
the row of the same `by` group whose `where` is `is`: replica to primary.
`{ "op": "parent", "by": "cluster", "name": "pod", "where": "is_primary", "is": "1", "as": "from" }`

**`state`** adds a column `state` (or `as`) holding `ok`, `warn` or `crit` per row:
`{ "op": "state", "col": "errors", "warn": 10, "crit": 100 }`.
Higher is worse unless `"lower_is_worse": true`. Point a widget's `state` field at it.

### A complete transform

SigNoz answers a logs time series with `data.data.results[0].aggregations[0].series`, a list of
`{ "labels": [...], "values": [ {"timestamp": 1797662700000, "value": 3}, ... ] }`.
To get "errors by service" rows with a total per service:

```json
"transform": [
  { "op": "select", "path": "data.data.results[0].aggregations[0].series" },
  { "op": "map", "fields": { "service": "label('service.name')", "errors": "sum(values[*].value)" } },
  { "op": "sort", "col": "errors", "order": "desc" },
  { "op": "top", "n": 8 },
  { "op": "state", "col": "errors", "warn": 10, "crit": 100 }
]
```

and for a time series widget, one row per point:

```json
"transform": [
  { "op": "select", "path": "data.data.results[0].aggregations[0].series" },
  { "op": "map", "each": "values", "fields": { "service": "$label('service.name')", "t": "timestamp", "errors": "value" } }
],
"widget": { "type": "timeseries", "x": "t", "y": "errors", "series": "service" }
```

## 6. Limits

| What | Limit |
|---|---|
| File size | 256 KB |
| Panels per dashboard | 40 |
| Transform steps per panel | 20 |
| Rows after `map` | 5000 |
| Answer from SigNoz | 8 MB |
| Dashboards in the folder | 64 |
| `refresh` | `off`, 15 s, 30 s, 1 m, 5 m (never faster than 15 s) |
| Requests at once | 4 in the whole app, 1 per panel |
| Wait for SigNoz | 20 s, then the panel shows the last answer dimmed |

## 7. Checking your file

You cannot run Kuberdev, but you can check most of the file before the person sees it:

1. Run each panel's `query` once with the SigNoz MCP (see [DATA.md](DATA.md)) with `{{from}}`,
   `{{to}}`, `{{step}}` replaced by real numbers and `{{namespaces}}` by a list like `('shop')`. Look
   at the real answer. Write the `select` path and the `map` expressions against it, not from memory.
2. Walk your transform on that answer by hand: after `map`, which columns exist? Does the
   widget's `value` / `label` / `x` / `y` name one of them?
3. Save the file. If something is wrong Kuberdev shows it **on the panel**, for example
   `Step 2 · map: label 'service' not found. The labels are: service.name`, or on the file, with a
   line and column, if the JSON itself is broken. If the person tells you what the panel says, fix
   that exact thing.
4. The first time a file appears (or after you change it) Kuberdev shows the person a review: what
   the file asks for, the live answer, and the output of every step, with Keep and Disable. Say in
   your reply that the review is waiting.

Common mistakes:

* A `select` path that skips the `data.data` wrapper (the answer is `{"status":"success","data":{"type":"...","data":{"results":[...]}}}`).
* `label('service')` when the label is `service.name`.
* A `map` without `each` on a time series, which gives one row per series, not per point.
* A `timeseries` `x` that is not a number: use the `timestamp` of each point (Unix ms).
* Two panels with the same `y` and different `h`.
* `{{namespaces}}` somewhere other than its own `AND` clause (see [DATA.md](DATA.md)).

## 8. A complete small dashboard

```json
{
  "schema": "kuberdev-dashboard/1",
  "title": "Checkout errors",
  "range": "1h",
  "refresh": "1m",
  "panels": [
    {
      "title": "Errors",
      "grid": { "x": 0, "y": 0, "w": 4, "h": 2 },
      "query": {
        "start": "{{from}}", "end": "{{to}}", "requestType": "scalar",
        "compositeQuery": { "queries": [ { "type": "builder_query", "spec": {
          "name": "A", "signal": "logs", "limit": 1,
          "filter": { "expression": "severity_text = 'ERROR' AND k8s.namespace.name IN {{namespaces}}" },
          "aggregations": [ { "expression": "count()" } ] } } ] }
      },
      "transform": [
        { "op": "select", "path": "data.data.results[0].data" },
        { "op": "map", "fields": { "errors": "[0]" } }
      ],
      "widget": { "type": "stat", "value": "errors", "sub": "in the range", "warn": 10, "crit": 100 }
    },
    {
      "title": "Errors by service",
      "grid": { "x": 4, "y": 0, "w": 8, "h": 2 },
      "query": {
        "start": "{{from}}", "end": "{{to}}", "requestType": "scalar",
        "compositeQuery": { "queries": [ { "type": "builder_query", "spec": {
          "name": "A", "signal": "logs", "limit": 8,
          "filter": { "expression": "severity_text = 'ERROR' AND k8s.namespace.name IN {{namespaces}}" },
          "groupBy": [ { "name": "service.name" } ],
          "aggregations": [ { "expression": "count()" } ],
          "order": [ { "key": { "name": "count()" }, "direction": "desc" } ] } } ] }
      },
      "transform": [
        { "op": "select", "path": "data.data.results[0].data" },
        { "op": "map", "fields": { "service": "[0]", "errors": "[1]" } },
        { "op": "state", "col": "errors", "warn": 10, "crit": 100 }
      ],
      "widget": { "type": "bar", "label": "service", "value": "errors", "state": "state" }
    }
  ]
}
```

Three larger working dashboards are in `examples/` next to this file (service health, pod error
logs, ingress and ALB). Copy one and change it: that is the quickest start.

## 9. What a person can do on the page

You do not write any of this; it is here so you design for it. Every chart answers the pointer:
hover shows the time (in the person's zone) and every series' value; the legend toggles a series on
a click and dims the others on hover; a click on a series, bar, row, node, arrow or problem opens
the detail drawer (the numbers, your `hint`, the query); a drag across a time series zooms every
panel to that span, with "Reset zoom" in the header. Arrow keys move the hover point; Esc closes
the drawer. Only panels near the screen are drawn, so a long page stays light.
