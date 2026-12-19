<!-- kuberdev-docs-rev: 2 -->
# Getting the data for a Kuberdev dashboard (for coding agents)

A panel's `query` is the body of one SigNoz **`POST /api/v5/query_range`** call. Kuberdev sends it
with the person's SigNoz API key (you never see or write the key) and gives the answer to the
panel's `transform`. How to write the file is in [AGENTS.md](AGENTS.md). This file is about the data.

## 1. Find what exists, with the SigNoz MCP server

If the SigNoz MCP server is connected to you, use it. Do not guess names. In this order:

1. **Services:** `signoz_list_services` (traced services) and
   `signoz_get_field_values` with `signal: "logs"`, `name: "service.name"` (services that log).
2. **Fields:** `signoz_get_field_keys` for `logs`, `traces` or `metrics`, to see attribute names
   (`k8s.namespace.name`, `k8s.pod.name`, `severity_text`, `http.status_code`, custom ones).
   `signoz_get_field_values` shows the values of one field.
3. **Metrics:** `signoz_list_metrics` with `searchText`, for names, type (gauge, sum) and unit.
4. **Run the query once** with `signoz_execute_builder_query` (it takes this same body, with real
   numbers for `start` and `end`) and **look at the answer**. Write the transform against that
   answer, not against this page.

If there is no MCP server, ask the person for the SigNoz field names, or copy a query from
SigNoz's own Explorer with "View query".

## 2. The request body

```json
{
  "start": "{{from}}",
  "end": "{{to}}",
  "schemaVersion": "v1",
  "requestType": "time_series",
  "compositeQuery": {
    "queries": [
      { "type": "builder_query",
        "spec": {
          "name": "A",
          "signal": "logs",
          "stepInterval": "{{step}}",
          "filter": { "expression": "severity_text = 'ERROR' AND k8s.namespace.name IN {{namespaces}}" },
          "groupBy": [ { "name": "service.name" } ],
          "aggregations": [ { "expression": "count()" } ],
          "order": [ { "key": { "name": "count()" }, "direction": "desc" } ],
          "limit": 10
        } } ]
  }
}
```

* `requestType` is one of **`time_series`** (numbers per time step), **`scalar`** (one number or a
  table, no time) and **`raw`** (individual rows: logs or spans). Kuberdev supports these three.
* `compositeQuery.queries` holds one to 24 `builder_query` or `builder_formula` objects with unique `name`s (`A`, `B`, or readable ones such as `lag`). Give the queries of a panel that reads many numbers readable names and pick them with `results[queryName=lag]`.
  Two queries are how you get a ratio: error count and total count, then a `compute` step.
* `spec.signal` is `logs`, `traces` or `metrics`.
* `spec.filter.expression` is SigNoz's filter language: `AND`, `OR`, parentheses, `=`, `!=`, `IN`,
  `>`, `CONTAINS`, `EXISTS`, `LIKE`. Put strings in single quotes.
* `spec.aggregations` : logs and traces use `{ "expression": "count()" }`, `avg(field)`, `sum(field)`,
  `p50(field)`, `p95(field)`, `p99(field)`, `max(field)`. Metrics use
  `{ "metricName": "k8s.pod.cpu.usage", "timeAggregation": "avg", "spaceAggregation": "sum" }`.
* `spec.groupBy` is a list of `{ "name": "<field>" }`.
* **Always set `limit`** and, for grouped queries, `order`. Without them SigNoz picks its own, and a
  grouped panel can get a thousand rows.
* For traces that count requests of a service, filter `isEntryPoint = true OR isRoot = true`, or
  every span of a request is counted.
* `start` and `end` may be left out: Kuberdev adds them from the time range at the top of the page.

### What Kuberdev fills in

Before sending, Kuberdev replaces these, anywhere in the body:

| Placeholder | Becomes |
|---|---|
| `"{{from}}"` | the start of the time range, Unix **milliseconds**, as a number (write it as a string with the quotes) |
| `"{{to}}"` | now, Unix milliseconds, as a number |
| `"{{step}}"` | a step in **seconds** that gives about 60 points over the range, as a number (use it for `stepInterval`) |
| `{{namespaces}}` | the namespace picked at the top of Kuberdev, written for a filter: `('payments')`. Use it as `k8s.namespace.name IN {{namespaces}}` |
| `{{context}}` | the kubectl context name, as text (for a filter like `k8s.cluster.name = '{{context}}'`) |

The four rules for `{{namespaces}}`:

* It is one namespace, or none. The picker at the top of Kuberdev is "all namespaces" by default.
* With none picked, Kuberdev **drops the whole `AND` clause that contains it**, so the panel covers all
  namespaces. Therefore write it as its own clause: `... AND k8s.namespace.name IN {{namespaces}}`.
  Do not put it inside parentheses with an `OR`.
* A namespace with characters other than letters, digits, `-`, `.` and `_` is refused, so a
  name cannot change the query.
* A `context` with a quote or backslash is refused.

Any other `{{...}}` is an error that names it.

## 3. What SigNoz answers

Every answer has the same outer shape. Your `select` path starts at the top of this JSON:

```json
{ "status": "success",
  "data": { "type": "time_series", "meta": { "rowsScanned": 541229, "durationMs": 176 },
            "data": { "results": [ ... one entry per query ... ] } } }
```

So the first useful path is `data.data.results[0]` (the first query). **Careful: `data.data`, not
`data`.** An answer may also carry a `warning` next to `data`; ignore it. An error answer has
`"status": "error"` and no results: Kuberdev shows SigNoz's message on the panel.

### `time_series`, logs, traces or metrics

```json
"results": [ { "queryName": "A", "aggregations": [ { "index": 0, "alias": "__result_0", "series": [
  { "labels": [ { "key": { "name": "service.name" }, "value": "payments-api" } ],
    "values": [ { "timestamp": 1797662700000, "partial": true, "value": 3 },
                { "timestamp": 1797663600000, "value": 22 } ] } ] } ] } ]
```

* One entry of `aggregations` per aggregation of the query (`aggregations[0]` is the first).
* `series` has one item per group; with no `groupBy` it has one item and `labels` may be empty.
* `labels` is a **list** of `{ "key": { "name" }, "value" }`. Read it with `label('service.name')`.
* `values` are the points. `timestamp` is Unix milliseconds. **Points are not always in time
  order**; the time series widget sorts them. `partial: true` marks the first and last step, which
  are cut by the range.
* Path to the series: `data.data.results[0].aggregations[0].series`.
* Per point rows: `{ "op": "map", "each": "values", "fields": { "service": "$label('service.name')", "t": "timestamp", "v": "value" } }`.
* One number per series: `{ "op": "map", "fields": { "service": "label('service.name')", "total": "sum(values[*].value)" } }`.

### `scalar`

```json
"results": [ { "queryName": "A",
  "columns": [ { "name": "service.name", "columnType": "group" }, { "name": "__result_0", "columnType": "aggregation" } ],
  "data": [ [ "payments-api", 68 ], [ "storefront", 41 ] ] } ]
```

* `data` is a list of rows, each a list: the group-by values first (in `groupBy` order), then one
  number per aggregation (in `aggregations` order). With no `groupBy`: `[[365097]]`.
* Path to the rows: `data.data.results[0].data`. Columns by position: `"service": "[0]"`, `"errors": "[1]"`.
* **With several queries** (`A`, `B`) each has its own entry in `results`:
  `results[0].data[0][0]` and `results[1].data[0][0]`. Use `{ "op": "select", "path": "data.data" }`
  then `map` with `"total": "results[0].data[0][0]", "errors": "results[1].data[0][0]"`: that is one row.

### `raw`

```json
"results": [ { "queryName": "A", "nextCursor": "", "rows": [
  { "timestamp": "2026-12-19T07:46:06.197603584Z",
    "data": { "body": { "message": "Auth service login failed" }, "severity_text": "ERROR",
              "resources_string": { "k8s.pod.name": "payments-api-58d5fc69c8-aaaaa", "service.name": "payments-api" },
              "attributes_string": { "code.function.name": "login" },
              "attributes_number": { "status_code": 401 } } } ] } ]
```

* Path to the rows: `data.data.results[0].rows`. Each row's `timestamp` is an ISO text; fields are
  under `data`.
* Resource attributes are in `data.resources_string`, log attributes in `data.attributes_string` and
  `data.attributes_number`. Names with dots need `["..."]`: `data.resources_string["k8s.pod.name"]`.
* `data.body` is the log text if the log is plain text, or an object (`data.body.message`) if the
  log is JSON. If a panel says "not a single value" for `data.body`, use `data.body.message` or the
  field that holds the text.
* Spans: `data.attributes_string`, `data.resources_string`, `data.name`, `data.duration_nano`,
  `data.trace_id`.
* Always set `limit` for `raw`, and `order` by `timestamp`. A panel keeps at most 5000 rows.

## 4. Units

* Trace durations (`duration_nano`) are **nanoseconds**: add `{ "op": "unit", "col": "p99", "from": "ns", "to": "ms" }`.
* Metrics carry a unit in `signoz_list_metrics` (`s`, `By`, `1`, `{cpu}`). A metric with unit `1` that is
  a ratio is shown as a percentage with `{ "op": "unit", "col": "cpu", "from": "ratio", "to": "%" }`.
* ALB log fields such as `target_processing_time` are **seconds**.

## 5. What a panel shows when something is wrong

Kuberdev says which part failed, in the panel. These are the cases and the fix:

| The panel says | Meaning | Fix |
|---|---|---|
| `Step 2 · map: ...` | A transform step could not work. It names what exists (keys, labels, columns). | Fix that step against the real answer. |
| `The transform ends with JSON` | No `map` made rows. | Add a `map` step. |
| `Widget: column "x" not found` | The widget names a column the rows do not have. It lists the ones they have. | Rename the field or add the column. |
| `401` / `403` | SigNoz refused the API key. | Not yours to fix: the person updates Settings, Plugins. |
| `SigNoz said ...` | The query was refused: wrong field, wrong aggregation. The message is SigNoz's. | Fix the query; test it with the MCP. |
| `No answer in 20 s` | The query is too heavy. | Narrow the filter, use a smaller range or `limit`. |
| `No data` | The query matched nothing. | Check the filter and the namespace. |
| `Not set up` | SigNoz is not connected in Kuberdev. | The person turns it on in Settings, Plugins. |
