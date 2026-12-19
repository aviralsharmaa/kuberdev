//! 02 Resources: the ten inventories of `RDEF` in design-options/futuristic-ui/app.js. Each tab
//! has a filter, an "N of M" count, and rows that trace into the chain. Rows are virtualized
//! (`ui.table`); the filtered index lists and lookup maps are rebuilt only when the snapshot
//! generation, the namespace filter or the filter text changes.
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const km = @import("../kube_model.zig");
const cm = @import("common.zig");
const glance = @import("../glance.zig");
const gui = @import("glance_ui.zig");

const Cache = struct {
    key: cm.Key = .{},
    rows: std.ArrayList(u32) = .empty,
    total: usize = 0,
    rows2: std.ArrayList(u32) = .empty,
    total2: usize = 0,
    /// At a glance: rows of each state before the chips (failing, degraded, healthy) and what
    /// the pickers can choose. `opts` lives in one of two arenas, so a popover that is open
    /// while the list is rebuilt still reads memory that is there.
    counts: [3]u32 = .{ 0, 0, 0 },
    opts: glance.Opts = .{},
    opt_arena: [2]?std.heap.ArenaAllocator = .{ null, null },
    flip: u1 = 0,
};
/// The state chips and picks of each tab.
var filters: [app.res_labels.len]glance.Filter = @splat(.{});
var caches: [app.res_labels.len]Cache = @splat(.{});

/// Lookups per snapshot generation.
const Maps = struct {
    gen: u64 = 0,
    arena: ?std.heap.ArenaAllocator = null,
    pod_metric: std.StringHashMapUnmanaged(u32) = .empty,
    node_metric: std.StringHashMapUnmanaged(u32) = .empty,
    pods_on_node: std.StringHashMapUnmanaged(u32) = .empty,
    eps: std.StringHashMapUnmanaged([2]usize) = .empty,
    svc: std.StringHashMapUnmanaged(void) = .empty,
    owner: std.StringHashMapUnmanaged([]const u8) = .empty,
    used: std.StringHashMapUnmanaged([]const u8) = .empty,
    ns_pods: std.StringHashMapUnmanaged([3]usize) = .empty,
    ns_wls: std.StringHashMapUnmanaged(usize) = .empty,
    ns_issues: std.StringHashMapUnmanaged(usize) = .empty,
};
var maps: Maps = .{};

fn k2(a: std.mem.Allocator, x: []const u8, y: []const u8) []const u8 {
    return std.fmt.allocPrint(a, "{s}\x00{s}", .{ x, y }) catch "";
}

fn ensureMaps(s: *app.State) *Maps {
    if (maps.arena != null and maps.gen == s.gen) return &maps;
    if (maps.arena) |*ar| _ = ar.reset(.retain_capacity) else maps.arena = .init(cm.heap);
    const keep = maps.arena.?;
    maps = .{ .arena = keep, .gen = s.gen };
    const a = maps.arena.?.allocator();
    const k = &s.kube;
    for (k.pod_metrics, 0..) |pm, i| maps.pod_metric.put(a, k2(a, pm.namespace, pm.name), @intCast(i)) catch {};
    for (k.node_metrics, 0..) |nm, i| maps.node_metric.put(a, nm.name, @intCast(i)) catch {};
    for (k.workload_items) |w| if (w.owner_name.len > 0) {
        maps.owner.put(a, k2(a, w.namespace, w.name), w.owner_name) catch {};
    };
    for (k.pod_items) |*p| {
        if (p.node_name.len > 0 and !std.mem.eql(u8, p.phase, "Succeeded") and !std.mem.eql(u8, p.phase, "Failed")) {
            const g = maps.pods_on_node.getOrPut(a, p.node_name) catch continue;
            if (!g.found_existing) g.value_ptr.* = 0;
            g.value_ptr.* += 1;
        }
        const np = maps.ns_pods.getOrPut(a, p.namespace) catch continue;
        if (!np.found_existing) np.value_ptr.* = .{ 0, 0, 0 };
        np.value_ptr[0] += 1;
        const sev = cm.podSev(p);
        if (sev != .ok) np.value_ptr[1] += 1;
        if (sev == .crit) np.value_ptr[2] += 1;
        const owner = ownerOf(p);
        for (p.config_refs) |r| addUsed(a, "cm", p.namespace, r, owner);
        for (p.secret_refs) |r| addUsed(a, "secret", p.namespace, r, owner);
        for (p.claim_refs) |r| addUsed(a, "pvc", p.namespace, r, owner);
    }
    for (k.workload_items) |w| if (!std.mem.eql(u8, w.kind, "ReplicaSet")) {
        const g = maps.ns_wls.getOrPut(a, w.namespace) catch continue;
        if (!g.found_existing) g.value_ptr.* = 0;
        g.value_ptr.* += 1;
    };
    for (k.endpoint_slice_items) |e| {
        const g = maps.eps.getOrPut(a, k2(a, e.namespace, e.service)) catch continue;
        if (!g.found_existing) g.value_ptr.* = .{ 0, 0 };
        g.value_ptr[0] += e.ready;
        g.value_ptr[1] += e.total;
    }
    for (k.network_items) |n| if (std.mem.eql(u8, n.kind, "Service")) {
        maps.svc.put(a, k2(a, n.namespace, n.name), {}) catch {};
    };
    if (s.fullGraph()) |g| for (g.issues) |iss| {
        const e = maps.ns_issues.getOrPut(a, iss.namespace) catch continue;
        if (!e.found_existing) e.value_ptr.* = 0;
        e.value_ptr.* += 1;
    };
    return &maps;
}

/// The workload that owns a pod: a ReplicaSet's Deployment, a Job's CronJob.
fn ownerOf(p: *const km.Pod) []const u8 {
    if (std.mem.eql(u8, p.owner_kind, "ReplicaSet") or std.mem.eql(u8, p.owner_kind, "Job")) {
        var buf: [600]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s}\x00{s}", .{ p.namespace, p.owner_name }) catch return p.owner_name;
        if (maps.owner.get(key)) |o| return o;
    }
    return if (p.owner_name.len > 0 and !std.mem.eql(u8, p.owner_name, "—")) p.owner_name else p.name;
}

fn addUsed(a: std.mem.Allocator, kind: []const u8, ns: []const u8, ref: []const u8, owner: []const u8) void {
    const key = std.fmt.allocPrint(a, "{s}\x00{s}\x00{s}", .{ kind, ns, ref }) catch return;
    const g = maps.used.getOrPut(a, key) catch return;
    if (!g.found_existing) {
        g.value_ptr.* = owner;
        return;
    }
    if (std.mem.indexOf(u8, g.value_ptr.*, owner) != null) return;
    if (std.mem.endsWith(u8, g.value_ptr.*, "…")) return;
    g.value_ptr.* = if (std.mem.count(u8, g.value_ptr.*, ",") >= 2)
        std.fmt.allocPrint(a, "{s}, …", .{g.value_ptr.*}) catch g.value_ptr.*
    else
        std.fmt.allocPrint(a, "{s}, {s}", .{ g.value_ptr.*, owner }) catch g.value_ptr.*;
}

fn usedBy(c: *ui.Context, kind: []const u8, ns: []const u8, n: []const u8) []const u8 {
    return maps.used.get(c.print("{s}\x00{s}\x00{s}", .{ kind, ns, n })) orelse "—";
}

// ---------------------------------------------------------------- page

pub fn draw(s: *app.State, c: *ui.Context) void {
    const ti = @intFromEnum(s.res_tab);
    const label = app.res_labels[ti];
    const pg = cm.page(c);
    th.pageHeader(c, "02 / Resources / ", label, label, c.print("{s} · click a row to trace it in the chain", .{cm.scopeText(c, s)}), pg.w);
    if (s.res_tab == .secrets) {
        th.note(c, "Privacy", "Metadata only. Kuberdev lists names, types, and key counts. It never reads, decodes, or shows secret values.");
        var gap = ui.div(c).h(14);
        gap.end();
    }
    const mp = ensureMaps(s);
    const cache = &caches[ti];
    const q = std.mem.trim(u8, s.res_filter[ti].text(), " \t");
    const fh = filters[ti].hash();
    const sh = s.glance.scope.hash();
    if (cache.key.changed(s.gen, &.{ s.namespace(), q, std.mem.asBytes(&fh), std.mem.asBytes(&sh) })) rebuild(s, s.res_tab, cache, q, mp);
    filterBar(s, c, ti, label, cache);
    if (s.kube_loading and s.synced_at_ms == 0) {
        cm.empty(c, c.print("Loading {s}…", .{if (s.kube.context().len > 0) s.kube.context() else "the cluster"}));
        return;
    }
    if (s.kube.issueText().len > 0 and s.kube.pod_items.len == 0 and s.kube.node_items.len == 0) {
        cm.empty(c, s.kube.issueText());
        return;
    }
    const two = s.res_tab == .network or s.res_tab == .autoscaling;
    const room = pg.h - (if (s.res_tab == .secrets) @as(f32, 160) else 112);
    const cap1 = if (two) @max(170, room * 0.55) else room;
    if (cache.rows.items.len == 0) cm.empty(c, if (filters[ti].any()) "No row matches the chips and pickers above." else c.print("Nothing here for {s}.", .{cm.scopeText(c, s)})) else switch (s.res_tab) {
        .pods => pods(s, c, cache.rows.items, cap1, mp),
        .nodes => nodes(s, c, cache.rows.items, cap1, mp),
        .namespaces => namespaces(s, c, cache.rows.items, cap1, mp),
        .network => services(s, c, cache.rows.items, cap1, mp),
        .configmaps => configMaps(s, c, cache.rows.items, cap1),
        .secrets => secrets(s, c, cache.rows.items, cap1),
        .events => events(s, c, cache.rows.items, cap1),
        .storage => storage(s, c, cache.rows.items, cap1),
        .autoscaling => hpas(s, c, cache.rows.items, cap1),
        .workloads => workloads(s, c, cache.rows.items, cap1),
    }
    if (two) {
        th.h2(c, if (s.res_tab == .network) "Ingresses" else "Vertical Pod Autoscaler");
        const cap2 = @max(170, room - cap1 - 60);
        if (cache.rows2.items.len == 0) {
            cm.empty(c, if (s.res_tab == .autoscaling and !s.kube.vpa_available) "The VerticalPodAutoscaler API is not installed in this cluster." else c.print("Nothing here for {s}.", .{cm.scopeText(c, s)}));
        } else if (s.res_tab == .network) ingresses(s, c, cache.rows2.items, cap2, mp) else vpas(s, c, cache.rows2.items, cap2);
    }
    savedViews(s, c, ti);
}

fn add(list: *std.ArrayList(u32), i: usize) void {
    list.append(cm.heap, @intCast(i)) catch {};
}

fn rebuild(s: *app.State, tab: app.ResTab, cache: *Cache, q: []const u8, mp: *Maps) void {
    cache.rows.clearRetainingCapacity();
    cache.rows2.clearRetainingCapacity();
    cache.total = 0;
    cache.total2 = 0;
    const k = &s.kube;
    switch (tab) {
        .pods => for (k.pod_items, 0..) |*p, i| {
            if (!s.inNamespace(p.namespace)) continue;
            cache.total += 1;
            if (cm.matches(&.{ p.name, p.namespace, p.phase, p.status_reason, p.last_termination_reason, p.node_name, p.image }, q)) add(&cache.rows, i);
        },
        .nodes => for (k.node_items, 0..) |n, i| {
            cache.total += 1;
            if (cm.matches(&.{ n.name, n.zone, n.instance_type, n.pressure, n.internal_ip }, q)) add(&cache.rows, i);
        },
        .namespaces => for (k.namespace_items, 0..) |n, i| {
            if (!s.inNamespace(n.name)) continue;
            cache.total += 1;
            if (cm.matches(&.{ n.name, n.phase }, q)) add(&cache.rows, i);
        },
        .network => {
            for (k.network_items, 0..) |n, i| {
                if (!std.mem.eql(u8, n.kind, "Service") or !s.inNamespace(n.namespace)) continue;
                cache.total += 1;
                if (cm.matches(&.{ n.name, n.namespace, n.exposure, n.endpoint }, q)) add(&cache.rows, i);
            }
            for (k.ingress_items, 0..) |n, i| {
                if (!s.inNamespace(n.namespace)) continue;
                cache.total2 += 1;
                const host = if (n.paths.len > 0) n.paths[0].host else "";
                if (cm.matches(&.{ n.name, n.namespace, host, n.load_balancer_hostname, n.group }, q)) add(&cache.rows2, i);
            }
        },
        .configmaps => for (k.config_map_items, 0..) |n, i| {
            if (!s.inNamespace(n.namespace)) continue;
            cache.total += 1;
            if (cm.matches(&.{ n.name, n.namespace }, q)) add(&cache.rows, i);
        },
        .secrets => for (k.secret_items, 0..) |n, i| {
            if (!s.inNamespace(n.namespace)) continue;
            cache.total += 1;
            if (cm.matches(&.{ n.name, n.namespace, n.secret_type }, q)) add(&cache.rows, i);
        },
        .events => {
            for (k.event_items, 0..) |e, i| {
                if (!s.inNamespace(e.namespace)) continue;
                cache.total += 1;
                if (cm.matches(&.{ e.reason, e.namespace, e.event_type, e.object_name, e.object_kind, e.message }, q)) add(&cache.rows, i);
            }
            std.mem.sort(u32, cache.rows.items, k.event_items, struct {
                fn lt(ev: []const km.Event, a: u32, b: u32) bool {
                    return std.mem.order(u8, ev[a].last_seen, ev[b].last_seen) == .gt;
                }
            }.lt);
        },
        .storage => for (k.storage_items, 0..) |n, i| {
            if (!std.mem.eql(u8, n.kind, "PersistentVolumeClaim") or !s.inNamespace(n.namespace)) continue;
            cache.total += 1;
            if (cm.matches(&.{ n.name, n.namespace, n.status, n.storage_class, n.claim }, q)) add(&cache.rows, i);
        },
        .autoscaling => for (k.autoscaler_items, 0..) |n, i| {
            if (!s.inNamespace(n.namespace)) continue;
            const vpa = std.mem.eql(u8, n.kind, "VerticalPodAutoscaler");
            if (vpa) cache.total2 += 1 else cache.total += 1;
            if (!cm.matches(&.{ n.name, n.namespace, n.target, n.metric, n.mode }, q)) continue;
            if (vpa) add(&cache.rows2, i) else add(&cache.rows, i);
        },
        .workloads => for (k.workload_items, 0..) |w, i| {
            if (std.mem.eql(u8, w.kind, "ReplicaSet") or !s.inNamespace(w.namespace)) continue;
            cache.total += 1;
            if (cm.matches(&.{ w.name, w.namespace, w.kind, w.status, w.image }, q)) add(&cache.rows, i);
        },
    }
    facets(s, tab, cache, mp);
}

// ---------------------------------------------------------------- state of a row

fn nodeSev(n: *const km.Node, metric: ?km.NodeMetric) topology.Sev {
    var sev: topology.Sev = if (!n.ready) .crit else if (n.pressure.len > 0) .warn else .ok;
    if (metric) |x| sev = sev.worst(th.pctSev(x.cpu_percent)).worst(th.pctSev(x.memory_percent));
    return sev;
}

fn nsSev(n: *const km.Namespace, st: [3]usize) topology.Sev {
    return if (st[2] > 0) .crit else if (st[1] > 0 or !std.mem.eql(u8, n.phase, "Active")) .warn else .ok;
}

fn svcSev(eps: ?[2]usize) topology.Sev {
    return if (eps) |e| (if (e[1] == 0) .warn else if (e[0] == e[1]) .ok else if (e[0] == 0) .crit else .warn) else .ok;
}

fn eventSev(e: *const km.Event) topology.Sev {
    return if (std.mem.eql(u8, e.reason, "OOMKilled")) .crit else if (std.mem.eql(u8, e.event_type, "Warning")) .warn else .ok;
}

fn pvcSev(n: *const km.Storage) topology.Sev {
    return if (std.mem.eql(u8, n.status, "Bound")) .ok else if (std.mem.eql(u8, n.status, "Lost")) .crit else .warn;
}

fn hpaAtMax(n: *const km.Autoscaler) bool {
    const cur = std.fmt.parseInt(i64, n.current, 10) catch n.current_replicas;
    return n.max_replicas > 0 and cur >= n.max_replicas;
}

/// Which pickers a tab offers: rows without owners, nodes or labels have none to choose by.
const Picks = struct { owner: bool = false, label: bool = false, node: bool = false };

fn picksOf(tab: app.ResTab) Picks {
    return switch (tab) {
        .pods => .{ .owner = true, .label = true, .node = true },
        .workloads => .{ .label = true },
        else => .{},
    };
}

/// The fact of row `i` of `tab`: its state, and what the pickers choose by.
fn factOf(s: *app.State, tab: app.ResTab, i: u32, mp: *Maps, al: std.mem.Allocator) glance.RowFact {
    const k = &s.kube;
    return switch (tab) {
        .pods => .{ .sev = cm.podSev(&k.pod_items[i]), .owner = ownerOf(&k.pod_items[i]), .node = k.pod_items[i].node_name, .labels = k.pod_items[i].labels },
        .nodes => .{ .sev = nodeSev(&k.node_items[i], if (mp.node_metric.get(k.node_items[i].name)) |mi| k.node_metrics[mi] else null) },
        .namespaces => .{ .sev = nsSev(&k.namespace_items[i], mp.ns_pods.get(k.namespace_items[i].name) orelse [3]usize{ 0, 0, 0 }) },
        .network => .{ .sev = svcSev(mp.eps.get(k2(al, k.network_items[i].namespace, k.network_items[i].name))) },
        .events => .{ .sev = eventSev(&k.event_items[i]) },
        .storage => .{ .sev = pvcSev(&k.storage_items[i]) },
        .autoscaling => .{ .sev = if (hpaAtMax(&k.autoscaler_items[i])) .warn else .ok },
        .workloads => .{ .sev = cm.wlSev(&k.workload_items[i]), .labels = k.workload_items[i].selector },
        .configmaps, .secrets => .{ .sev = .ok },
    };
}

/// Counts the rows of the first table by state, applies the chips and pickers, and puts the
/// failing rows first. Runs with the rest of `rebuild`, so only when the snapshot, the scope, the
/// text or a facet changed.
fn facets(s: *app.State, tab: app.ResTab, cache: *Cache, mp: *Maps) void {
    const ti = @backingInt(tab);
    // The next arena is the one not in use: the other keeps what an open popover reads.
    cache.flip ^= 1;
    if (cache.opt_arena[cache.flip]) |*ar| _ = ar.reset(.retain_capacity) else cache.opt_arena[cache.flip] = .init(cm.heap);
    const al = cache.opt_arena[cache.flip].?.allocator();
    const facts = al.alloc(glance.RowFact, cache.rows.items.len) catch return;
    for (cache.rows.items, facts) |i, *f| {
        f.* = factOf(s, tab, i, mp, al);
    }
    glance.facet(al, &cache.rows, facts, &filters[ti], &cache.counts, &cache.opts);
}

// ---------------------------------------------------------------- tabs

fn pods(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32, mp: *Maps) void {
    const cols = [_]cm.Col{ .{ .title = "Name" }, .{ .title = "Namespace", .w = 130 }, .{ .title = "Status", .w = 200 }, .{ .title = "Restarts", .w = 74, .right = true }, .{ .title = "CPU", .w = 64, .right = true }, .{ .title = "Memory / limit", .w = 210 }, .{ .title = "Node", .w = 170 }, .{ .title = "Age", .w = 52 }, .{ .title = "", .w = 100, .right = true } };
    const now = cm.nowUnix(s);
    var tb = cm.table(c, &s.res_table[0], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const p = &s.kube.pod_items[rows[r]];
        const sev = cm.podSev(p);
        const metric: ?km.PodMetric = if (mp.pod_metric.get(c.print("{s}\x00{s}", .{ p.namespace, p.name }))) |mi| s.kube.pod_metrics[mi] else null;
        const tid = c.print("pod:{s}/{s}", .{ p.namespace, p.name });
        if (tb.clicked()) cm.traceTo(s, tid);
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, p.name, sev),
            1 => cm.m(c, p.namespace),
            2 => th.status(c, sev, cm.podStatus(c, p)),
            3 => ui.text(c, c.print("{d}", .{p.restarts}), .{ .size = 11.5, .mono = true, .color = if (p.restarts >= 5) th.warn else th.bone2 }),
            4 => cm.m(c, if (metric) |x| c.print("{d:.0}m", .{x.cpu_millicores}) else ""),
            5 => if (metric) |x| {
                var row = ui.div(c).row().gap(8).itemsCenter();
                defer row.end();
                if (p.memory_limit_bytes > 0) th.bar(c, x.memory_bytes / p.memory_limit_bytes * 100);
                cm.mAfter(c, if (p.memory_limit_bytes > 0) cm.bar_w else 0, c.print("{s} / {s}", .{ cm.bytes(c, x.memory_bytes), if (p.memory_limit_bytes > 0) cm.bytes(c, p.memory_limit_bytes) else "no limit" }));
            } else cm.m(c, ""),
            6 => cm.m(c, p.node_name),
            7 => cm.m(c, cm.age(c, p.created_at, now)),
            else => cm.traceCell(s, c, &tb, tid),
        };
    }
    tb.end();
}

fn nodes(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32, mp: *Maps) void {
    const cols = [_]cm.Col{ .{ .title = "Name" }, .{ .title = "Zone", .w = 120 }, .{ .title = "Instance", .w = 120 }, .{ .title = "CPU", .w = 120 }, .{ .title = "Memory", .w = 120 }, .{ .title = "Pods", .w = 84, .right = true }, .{ .title = "Condition", .w = 170 }, .{ .title = "Age", .w = 52 }, .{ .title = "", .w = 100, .right = true } };
    const now = cm.nowUnix(s);
    var tb = cm.table(c, &s.res_table[1], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const n = &s.kube.node_items[rows[r]];
        const metric: ?km.NodeMetric = if (mp.node_metric.get(n.name)) |mi| s.kube.node_metrics[mi] else null;
        const sev = nodeSev(n, metric);
        const tid = c.print("node:{s}", .{n.name});
        if (tb.clicked()) cm.traceTo(s, tid);
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, n.name, sev),
            1 => cm.m(c, n.zone),
            2 => cm.m(c, n.instance_type),
            3, 4 => if (metric) |x| {
                const v = if (col == 3) x.cpu_percent else x.memory_percent;
                var row = ui.div(c).row().gap(8).itemsCenter();
                defer row.end();
                th.bar(c, v);
                ui.text(c, c.print("{d:.0}%", .{v}), .{ .size = 11.5, .mono = true, .color = th.pctColor(v) });
            } else cm.m(c, ""),
            5 => cm.m(c, if (n.pods_capacity > 0) c.print("{d} / {d}", .{ mp.pods_on_node.get(n.name) orelse 0, n.pods_capacity }) else c.print("{d}", .{mp.pods_on_node.get(n.name) orelse 0})),
            6 => th.status(c, sev, if (!n.ready) "NotReady" else if (n.pressure.len > 0) n.pressure else "Ready"),
            7 => cm.m(c, cm.age(c, n.created_at, now)),
            else => cm.traceCell(s, c, &tb, tid),
        };
    }
    tb.end();
}

fn namespaces(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32, mp: *Maps) void {
    const cols = [_]cm.Col{ .{ .title = "Name" }, .{ .title = "Status", .w = 210 }, .{ .title = "Workloads", .w = 96, .right = true }, .{ .title = "Pods", .w = 80, .right = true }, .{ .title = "Issue paths", .w = 104, .right = true }, .{ .title = "Age", .w = 60 }, .{ .title = "", .w = 100, .right = true } };
    const now = cm.nowUnix(s);
    var tb = cm.table(c, &s.res_table[2], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const n = &s.kube.namespace_items[rows[r]];
        const st = mp.ns_pods.get(n.name) orelse [3]usize{ 0, 0, 0 };
        const iss = mp.ns_issues.get(n.name) orelse 0;
        const sev = nsSev(n, st);
        const tid = c.print("ns:{s}", .{n.name});
        if (tb.clicked()) cm.traceTo(s, tid);
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, n.name, sev),
            1 => th.status(c, sev, if (!std.mem.eql(u8, n.phase, "Active")) n.phase else if (st[1] > 0) c.print("{d} pod{s} not ready", .{ st[1], if (st[1] == 1) "" else "s" }) else "Active"),
            2 => cm.m(c, c.print("{d}", .{mp.ns_wls.get(n.name) orelse 0})),
            3 => cm.m(c, c.print("{d}", .{st[0]})),
            4 => cm.m(c, if (iss > 0) c.print("{d}", .{iss}) else "—"),
            5 => cm.m(c, cm.age(c, n.created_at, now)),
            else => cm.traceCell(s, c, &tb, tid),
        };
    }
    tb.end();
}

fn portsText(c: *ui.Context, ports: []const u16) []const u8 {
    if (ports.len == 0) return "";
    var out: []const u8 = c.print("{d}", .{ports[0]});
    for (ports[1..@min(ports.len, 4)]) |p| out = c.print("{s}, {d}", .{ out, p });
    if (ports.len > 4) out = c.print("{s} +{d}", .{ out, ports.len - 4 });
    return out;
}

fn services(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32, mp: *Maps) void {
    const cols = [_]cm.Col{ .{ .title = "Service" }, .{ .title = "Namespace", .w = 130 }, .{ .title = "Type", .w = 104 }, .{ .title = "Cluster IP", .w = 150 }, .{ .title = "Ports", .w = 100 }, .{ .title = "Endpoints", .w = 120 }, .{ .title = "Port-forward", .w = 380 }, .{ .title = "", .w = 100, .right = true } };
    var tb = cm.table(c, &s.res_table[3], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const n = &s.kube.network_items[rows[r]];
        const eps = mp.eps.get(c.print("{s}\x00{s}", .{ n.namespace, n.name }));
        const sev = svcSev(eps);
        const tid = c.print("svc:{s}/{s}", .{ n.namespace, n.name });
        if (tb.clicked()) cm.traceTo(s, tid);
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, n.name, sev),
            1 => cm.m(c, n.namespace),
            2 => cm.m(c, n.exposure),
            3 => cm.m(c, n.endpoint),
            4 => cm.m(c, portsText(c, n.ports)),
            5 => if (eps) |e| th.status(c, sev, c.print("{d}/{d} ready", .{ e[0], e[1] })) else cm.faint(c, "— none"),
            6 => if (n.ports.len > 0) {
                const p = n.ports[0];
                cm.copyCmd(s, c, c.print("kubectl -n {s} port-forward svc/{s} {d}:{d}", .{ n.namespace, n.name, if (p < 1024) @as(u32, p) + 8000 else p, p }));
            } else cm.faint(c, "—"),
            else => cm.traceCell(s, c, &tb, tid),
        };
    }
    tb.end();
}

fn ingresses(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32, mp: *Maps) void {
    const cols = [_]cm.Col{ .{ .title = "Ingress" }, .{ .title = "Namespace", .w = 130 }, .{ .title = "Host", .w = 200 }, .{ .title = "Paths", .w = 260 }, .{ .title = "Load balancer", .w = 200 }, .{ .title = "Status", .w = 190 }, .{ .title = "", .w = 100, .right = true } };
    var tb = cm.table(c, &s.res_table2[3], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const n = &s.kube.ingress_items[rows[r]];
        var missing: []const u8 = "";
        var paths: []const u8 = "";
        for (n.paths, 0..) |p, i| {
            if (i < 3) paths = c.print("{s}{s}{s} → {s}:{s}", .{ paths, if (i > 0) " · " else "", if (p.path.len > 0) p.path else "/", p.service, p.port });
            if (p.service.len > 0 and mp.svc.get(c.print("{s}\x00{s}", .{ n.namespace, p.service })) == null and std.mem.indexOf(u8, missing, p.service) == null)
                missing = if (missing.len == 0) p.service else c.print("{s}, {s}", .{ missing, p.service });
        }
        const lb = lbName(s, n.load_balancer_hostname);
        const sev: topology.Sev = if (missing.len > 0) .warn else if (n.load_balancer_hostname.len == 0) .warn else .ok;
        const tid = c.print("ing:{s}/{s}", .{ n.namespace, n.name });
        if (tb.clicked()) cm.traceTo(s, tid);
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, n.name, sev),
            1 => cm.m(c, n.namespace),
            2 => cm.m(c, if (n.paths.len > 0) n.paths[0].host else ""),
            3 => cm.m(c, paths),
            4 => cm.m(c, lb),
            5 => th.status(c, sev, if (missing.len > 0) c.print("{s} not found", .{missing}) else if (n.load_balancer_hostname.len == 0) "Not provisioned" else "Reconciled"),
            else => cm.traceCell(s, c, &tb, tid),
        };
    }
    tb.end();
}

/// The ALB name for an ingress's load balancer hostname, else the hostname.
fn lbName(s: *const app.State, host: []const u8) []const u8 {
    if (host.len == 0) return "";
    for (s.cloud.inventory.load_balancers) |lb| if (std.ascii.eqlIgnoreCase(lb.dns_name, host)) return lb.name;
    return host;
}

fn configMaps(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32) void {
    const cols = [_]cm.Col{ .{ .title = "Name" }, .{ .title = "Namespace", .w = 150 }, .{ .title = "Keys", .w = 70, .right = true }, .{ .title = "Used by", .w = 320 }, .{ .title = "", .w = 100, .right = true } };
    var tb = cm.table(c, &s.res_table[4], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const n = &s.kube.config_map_items[rows[r]];
        const tid = c.print("cm:{s}/{s}", .{ n.namespace, n.name });
        if (tb.clicked()) cm.traceTo(s, tid);
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, n.name, .ok),
            1 => cm.m(c, n.namespace),
            2 => cm.m(c, if (n.key_count > 0) c.print("{d}", .{n.key_count}) else ""),
            3 => cm.m(c, usedBy(c, "cm", n.namespace, n.name)),
            else => cm.traceCell(s, c, &tb, tid),
        };
    }
    tb.end();
}

fn secrets(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32) void {
    const cols = [_]cm.Col{ .{ .title = "Name" }, .{ .title = "Namespace", .w = 150 }, .{ .title = "Type", .w = 260 }, .{ .title = "Keys", .w = 64, .right = true }, .{ .title = "Used by", .w = 220 }, .{ .title = "Values", .w = 110 }, .{ .title = "", .w = 100, .right = true } };
    var tb = cm.table(c, &s.res_table[5], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const n = &s.kube.secret_items[rows[r]];
        const tid = c.print("secret:{s}/{s}", .{ n.namespace, n.name });
        if (tb.clicked()) cm.traceTo(s, tid);
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, n.name, .ok),
            1 => cm.m(c, n.namespace),
            2 => cm.m(c, n.secret_type),
            3 => cm.m(c, if (n.key_count > 0) c.print("{d}", .{n.key_count}) else ""),
            4 => cm.m(c, usedBy(c, "secret", n.namespace, n.name)),
            5 => cm.faint(c, "— not read"),
            else => cm.traceCell(s, c, &tb, tid),
        };
    }
    tb.end();
}

/// The chain id of an event's object, "" when the chain has no such hop.
fn eventTarget(c: *ui.Context, e: *const km.Event) []const u8 {
    const k = e.object_kind;
    if (std.mem.eql(u8, k, "Pod")) return c.print("pod:{s}/{s}", .{ e.namespace, e.object_name });
    if (std.mem.eql(u8, k, "Deployment") or std.mem.eql(u8, k, "StatefulSet") or std.mem.eql(u8, k, "DaemonSet") or std.mem.eql(u8, k, "CronJob")) return c.print("wl:{s}/{s}", .{ e.namespace, e.object_name });
    if (std.mem.eql(u8, k, "ReplicaSet") or std.mem.eql(u8, k, "Job")) {
        const owner = maps.owner.get(c.print("{s}\x00{s}", .{ e.namespace, e.object_name })) orelse e.object_name;
        return c.print("wl:{s}/{s}", .{ e.namespace, owner });
    }
    if (std.mem.eql(u8, k, "Service")) return c.print("svc:{s}/{s}", .{ e.namespace, e.object_name });
    if (std.mem.eql(u8, k, "Ingress")) return c.print("ing:{s}/{s}", .{ e.namespace, e.object_name });
    if (std.mem.eql(u8, k, "Node")) return c.print("node:{s}", .{e.object_name});
    if (std.mem.eql(u8, k, "HorizontalPodAutoscaler")) return c.print("hpa:{s}/{s}", .{ e.namespace, e.object_name });
    if (std.mem.eql(u8, k, "PersistentVolumeClaim")) return c.print("pvc:{s}/{s}", .{ e.namespace, e.object_name });
    if (std.mem.eql(u8, k, "Namespace")) return c.print("ns:{s}", .{e.object_name});
    return "";
}

fn events(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32) void {
    const cols = [_]cm.Col{ .{ .title = "Age", .w = 56 }, .{ .title = "Type", .w = 104 }, .{ .title = "Reason", .w = 190 }, .{ .title = "Object", .w = 280 }, .{ .title = "Namespace", .w = 130 }, .{ .title = "Message" }, .{ .title = "", .w = 100, .right = true } };
    const now = cm.nowUnix(s);
    var tb = cm.table(c, &s.res_table[6], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const e = &s.kube.event_items[rows[r]];
        const sev = eventSev(e);
        const target = eventTarget(c, e);
        if (tb.clicked()) {
            if (target.len > 0) cm.traceTo(s, target) else s.toast(c.print("Not linked · The chain has no {s} hops. It draws namespaces, workloads, pods, Services, Ingresses, nodes, HPAs and claims.", .{e.object_kind}));
        }
        while (tb.cell()) |col| switch (col) {
            0 => cm.m(c, cm.age(c, e.last_seen, now)),
            1 => th.status(c, sev, e.event_type),
            2 => cm.name(c, e.reason, sev),
            3 => cm.m(c, c.print("{s}/{s}", .{ std.ascii.lowerString(c.alloc().alloc(u8, e.object_kind.len) catch @constCast(e.object_kind), e.object_kind), e.object_name })),
            4 => cm.m(c, if (e.namespace.len > 0) e.namespace else "—"),
            5 => cm.body(c, e.message),
            else => if (target.len > 0) cm.traceCell(s, c, &tb, target) else cm.m(c, ""),
        };
    }
    tb.end();
}

fn storage(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32) void {
    const cols = [_]cm.Col{ .{ .title = "Claim" }, .{ .title = "Namespace", .w = 130 }, .{ .title = "Status", .w = 110 }, .{ .title = "Capacity", .w = 90 }, .{ .title = "Class", .w = 120 }, .{ .title = "Volume", .w = 280 }, .{ .title = "Used by", .w = 200 }, .{ .title = "", .w = 100, .right = true } };
    var tb = cm.table(c, &s.res_table[7], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const n = &s.kube.storage_items[rows[r]];
        const sev = pvcSev(n);
        const tid = c.print("pvc:{s}/{s}", .{ n.namespace, n.name });
        if (tb.clicked()) cm.traceTo(s, tid);
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, n.name, sev),
            1 => cm.m(c, n.namespace),
            2 => th.status(c, sev, n.status),
            3 => cm.m(c, n.capacity),
            4 => cm.m(c, n.storage_class),
            5 => cm.m(c, n.claim),
            6 => cm.m(c, usedBy(c, "pvc", n.namespace, n.name)),
            else => cm.traceCell(s, c, &tb, tid),
        };
    }
    tb.end();
}

fn hpas(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32) void {
    const cols = [_]cm.Col{ .{ .title = "HPA" }, .{ .title = "Namespace", .w = 130 }, .{ .title = "Target", .w = 240 }, .{ .title = "Replicas", .w = 120 }, .{ .title = "Metric", .w = 240 }, .{ .title = "State", .w = 160 }, .{ .title = "", .w = 100, .right = true } };
    var tb = cm.table(c, &s.res_table[8], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const n = &s.kube.autoscaler_items[rows[r]];
        const at_max = hpaAtMax(n);
        const sev: topology.Sev = if (at_max) .warn else .ok;
        const tid = c.print("hpa:{s}/{s}", .{ n.namespace, n.name });
        if (tb.clicked()) cm.traceTo(s, tid);
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, n.name, sev),
            1 => cm.m(c, n.namespace),
            2 => cm.m(c, n.target),
            3 => {
                var row = ui.div(c).row().gap(6).itemsCenter();
                defer row.end();
                cm.m(c, n.current);
                cm.faint(c, c.print("({d}–{d})", .{ n.min_replicas, n.max_replicas }));
            },
            4 => if (n.current_percent) |v| {
                var row = ui.div(c).row().gap(8).itemsCenter();
                defer row.end();
                th.bar(c, v);
                cm.m(c, c.print("{s} {d:.0}% / {d:.0}%", .{ if (n.metric.len > 0) n.metric else "cpu", v, n.target_percent orelse 0 }));
            } else cm.m(c, ""),
            5 => th.status(c, sev, if (at_max) "At max replicas" else "Scaling"),
            else => cm.traceCell(s, c, &tb, tid),
        };
    }
    tb.end();
}

fn vpas(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32) void {
    const cols = [_]cm.Col{ .{ .title = "VPA" }, .{ .title = "Namespace", .w = 130 }, .{ .title = "Target", .w = 240 }, .{ .title = "Mode", .w = 100 }, .{ .title = "Recommendation", .w = 260 }, .{ .title = "", .w = 100, .right = true } };
    var tb = cm.table(c, &s.res_table2[8], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const n = &s.kube.autoscaler_items[rows[r]];
        const slash = std.mem.indexOfScalar(u8, n.target, '/');
        const wl = if (slash) |i| n.target[i + 1 ..] else n.target;
        const tid = c.print("wl:{s}/{s}", .{ n.namespace, wl });
        if (tb.clicked()) cm.traceTo(s, tid);
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, n.name, .ok),
            1 => cm.m(c, n.namespace),
            2 => cm.m(c, n.target),
            3 => cm.m(c, n.mode),
            4 => cm.m(c, n.recommendation),
            else => cm.traceCell(s, c, &tb, tid),
        };
    }
    tb.end();
}

fn workloads(s: *app.State, c: *ui.Context, rows: []const u32, cap: f32) void {
    const cols = [_]cm.Col{ .{ .title = "Name" }, .{ .title = "Kind", .w = 110 }, .{ .title = "Namespace", .w = 130 }, .{ .title = "Ready", .w = 100 }, .{ .title = "Image", .w = 300 }, .{ .title = "Strategy", .w = 130 }, .{ .title = "Age", .w = 52 }, .{ .title = "", .w = 100, .right = true } };
    const now = cm.nowUnix(s);
    var tb = cm.table(c, &s.res_table[9], &cols, rows.len, cm.tableHeight(rows.len, cap));
    while (tb.next()) |r| {
        const w = &s.kube.workload_items[rows[r]];
        const sev = cm.wlSev(w);
        const target = if (std.mem.eql(u8, w.kind, "Job") and w.owner_name.len > 0) w.owner_name else w.name;
        const tid = c.print("wl:{s}/{s}", .{ w.namespace, target });
        if (tb.clicked()) cm.traceTo(s, tid);
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, w.name, sev),
            1 => cm.m(c, w.kind),
            2 => cm.m(c, w.namespace),
            3 => th.status(c, sev, c.print("{d}/{d}", .{ w.ready, w.desired })),
            4 => cm.m(c, w.image),
            5 => cm.m(c, w.strategy),
            6 => cm.m(c, cm.age(c, w.created_at, now)),
            else => cm.traceCell(s, c, &tb, tid),
        };
    }
    tb.end();
}

// ---------------------------------------------------------------- chips, pickers, saved views

const PickKind = enum { none, owner, label, node, save };
var pick: PickKind = .none;
var pick_tab: usize = 0;
var pick_anchor: ui.Rect = .{};
var pick_search: ui.TextBuffer = .{};
var save_name: ui.TextBuffer = .{};

pub fn closePicker() void {
    pick = .none;
}

fn openPicker(kind: PickKind, tab: usize, anchor: ui.Rect) void {
    pick = if (pick == kind and pick_tab == tab) .none else kind;
    pick_tab = tab;
    pick_anchor = anchor;
    pick_search.set("");
    save_name.set("");
}

/// A pick as a chip with a cross: "owner: payments-worker ✕".
fn pickChip(c: *ui.Context, kind: []const u8, value: []const u8) bool {
    var b = ui.div(c).row().h(22).px(8).gap(6).itemsCenter().control().bg(th.ink1).border(th.rule2).hover(th.ink2);
    defer b.end();
    const style: ui.TextStyle = .{ .size = 11, .mono = true, .color = th.bone2 };
    ui.text(c, c.print("{s}: {s}", .{ kind, th.fit(c, value, style, 180) }), style);
    ui.text(c, "✕", .{ .size = 10, .mono = true, .color = th.bone4 });
    return b.clicked();
}

fn filterBar(s: *app.State, c: *ui.Context, ti: usize, label: []const u8, cache: *Cache) void {
    const f = &filters[ti];
    const pk = picksOf(s.res_tab);
    var bar = ui.div(c).row().wFull().gap(8).pb(12).itemsCenter();
    defer bar.end();
    {
        var fld = ui.div(c).row().w(300).h(28).px(10).itemsCenter().bg(th.ink1).border(th.rule2);
        defer fld.end();
        _ = ui.textField(c, &s.res_filter[ti], .{ .placeholder = c.print("Filter {s}", .{std.ascii.lowerString(c.alloc().alloc(u8, label.len) catch @constCast(label), label)}), .width = .fill, .bare = true, .size = 12 });
    }
    if (gui.chip(c, "Failing", cache.counts[0], .crit, f.mask & glance.bit_fail != 0)) f.mask ^= glance.bit_fail;
    if (gui.chip(c, "Degraded", cache.counts[1], .warn, f.mask & glance.bit_degr != 0)) f.mask ^= glance.bit_degr;
    if (gui.chip(c, "Healthy", cache.counts[2], .plain, f.mask & glance.bit_ok != 0)) f.mask ^= glance.bit_ok;
    var gap = ui.div(c).w(8);
    gap.end();
    inline for (.{ .{ "owner", &f.owner }, .{ "label", &f.label }, .{ "node", &f.node } }) |e| {
        var i: usize = 0;
        while (i < e[1].n) {
            if (pickChip(c, e[0], e[1].name(i))) {
                var copy: [96]u8 = undefined;
                const v = e[1].name(i);
                @memcpy(copy[0..v.len], v);
                e[1].toggle(copy[0..v.len]);
            } else i += 1;
        }
    }
    if (pk.owner and gui.chip(c, "+ Owner", null, .plain, pick == .owner and pick_tab == ti)) openPicker(.owner, ti, gui.last_rect);
    if (pk.label and gui.chip(c, "+ Label", null, .plain, pick == .label and pick_tab == ti)) openPicker(.label, ti, gui.last_rect);
    if (pk.node and gui.chip(c, "+ Node", null, .plain, pick == .node and pick_tab == ti)) openPicker(.node, ti, gui.last_rect);
    var sp = ui.div(c).grow();
    sp.end();
    th.mono(c, c.print("{d} of {d}{s}", .{ cache.rows.items.len, cache.total, if (s.res_tab == .nodes) " · cluster-scoped" else "" }), 11, th.bone4);
    if (s.res_tab == .network or s.res_tab == .autoscaling) th.mono(c, c.print("· {d} of {d} {s}", .{ cache.rows2.items.len, cache.total2, if (s.res_tab == .network) "ingresses" else "VPAs" }), 11, th.bone4);
    if (gui.small(c, "Save view", false)) openPicker(.save, ti, gui.last_rect);
}

fn savedViews(s: *app.State, c: *ui.Context, ti: usize) void {
    const g = &s.glance;
    var gap = ui.div(c).h(14);
    gap.end();
    var box = ui.div(c).row().wFull().gap(10).px(12).py(10).itemsCenter().bg(th.ink1).border(th.rule2);
    defer box.end();
    var edge = ui.div(c).size(2, 14).bg(th.sig);
    edge.end();
    ui.text(c, "SAVED VIEWS", .{ .size = 10, .weight = .semibold, .mono = true, .color = th.sig });
    var any = false;
    var apply: ?usize = null;
    var drop: ?usize = null;
    for (g.views[0..g.n_views], 0..) |*v, i| {
        if (v.tab != ti) continue;
        if (any) th.mono(c, "·", 12, th.bone4);
        any = true;
        var chip = ui.div(c).row().gap(6).itemsCenter();
        defer chip.end();
        var name = ui.div(c).control().hover(th.ink2).px(2);
        if (name.clicked()) apply = i;
        ui.text(c, v.nameText(), .{ .size = 12, .color = th.bone2 });
        name.end();
        var x = ui.div(c).control().px(2);
        if (x.clicked()) drop = i;
        ui.tooltip(c, x.interaction(), "Delete this view");
        ui.text(c, "✕", .{ .size = 9, .mono = true, .color = th.bone4 });
        x.end();
    }
    if (!any) ui.text(c, "Save view keeps the state chips and picks of this table under a name.", .{ .size = 12, .color = th.bone3 });
    if (apply) |i| {
        const v = &g.views[i];
        filters[ti] = v.filter;
        s.res_filter[ti].set(v.textValue());
    }
    if (drop) |i| g.removeView(i);
}

/// The picker and the save-view popover, over the whole window.
pub fn overlay(s: *app.State, c: *ui.Context) void {
    if (pick == .none) return;
    if (s.route != .resources or @backingInt(s.res_tab) != pick_tab) return closePicker();
    var back = ui.div(c).absolute().wFull().hFull();
    if (back.clicked()) closePicker();
    back.end();
    const cache = &caches[pick_tab];
    const f = &filters[pick_tab];
    const w: f32 = 300;
    const x = @max(8, @min(pick_anchor.x, c.size.w - w - 12));
    var pop = ui.div(c).absolute().offset(x, pick_anchor.y + pick_anchor.h + 4).w(w).column().bg(th.ink1).border(th.rule2).shadowMd();
    defer pop.end();
    _ = pop.interaction();
    {
        var head = ui.div(c).row().wFull().px(12).py(10).itemsCenter().justifyBetween().border(th.rule);
        defer head.end();
        th.label(c, switch (pick) {
            .owner => "Owner",
            .label => "Label",
            .node => "Node",
            else => "Save view",
        }, th.bone3);
        gui.kbd(c, "esc");
    }
    if (pick == .save) {
        {
            var body = ui.div(c).column().wFull().px(12).py(10).gap(6);
            defer body.end();
            th.mono(c, "A name for this table's state chips, pickers and filter text.", 10.5, th.bone3);
            var fld = ui.div(c).row().wFull().h(28).px(10).itemsCenter().bg(th.ink0).border(th.sig);
            defer fld.end();
            _ = ui.textField(c, &save_name, .{ .placeholder = "My payments", .width = .fill, .bare = true, .size = 12 });
        }
        var foot = ui.div(c).row().wFull().gap(8).px(12).py(10).itemsCenter().justifyEnd().border(th.rule);
        defer foot.end();
        const name = std.mem.trim(u8, save_name.text(), " ");
        if (gui.small(c, "Cancel", false)) closePicker();
        if (gui.small(c, "Save", true) and name.len > 0 and name.len <= glance.view_name_max) {
            var v: glance.View = .{ .tab = @intCast(pick_tab), .filter = f.* };
            @memcpy(v.name[0..name.len], name);
            v.name_len = @intCast(name.len);
            const q = std.mem.trim(u8, s.res_filter[pick_tab].text(), " \t");
            const qn = @min(q.len, v.text.len);
            @memcpy(v.text[0..qn], q[0..qn]);
            v.text_len = @intCast(qn);
            if (s.glance.addView(v)) s.toast("View saved") else s.toast("Sixteen views is the most: delete one first");
            closePicker();
        }
        return;
    }
    const picks: *glance.Picks = switch (pick) {
        .owner => &f.owner,
        .label => &f.label,
        else => &f.node,
    };
    const opts: []const glance.Opt = switch (pick) {
        .owner => cache.opts.owner,
        .label => cache.opts.label,
        else => cache.opts.node,
    };
    {
        var q = ui.div(c).row().wFull().px(12).py(8).border(th.rule);
        defer q.end();
        var fld = ui.div(c).row().wFull().h(28).px(10).itemsCenter().bg(th.ink0).border(th.sig);
        defer fld.end();
        _ = ui.textField(c, &pick_search, .{ .placeholder = switch (pick) {
            .owner => "Find an owner",
            .label => "Find a label (app=…)",
            else => "Find a node",
        }, .width = .fill, .bare = true, .size = 12 });
    }
    var chosen: ?[]const u8 = null;
    {
        var body = ui.div(c).column().wFull().maxH(300).scrollY().py(4);
        defer body.end();
        const q = std.mem.trim(u8, pick_search.text(), " ");
        var shown: usize = 0;
        for (opts) |o| {
            if (q.len > 0 and !cm.matches(&.{o.name}, q)) continue;
            if (shown >= 200) break;
            shown += 1;
            var row = ui.div(c).row().wFull().px(12).py(6).gap(9).itemsCenter().control().hover(th.ink2);
            defer row.end();
            if (row.clicked()) chosen = o.name;
            const on = picks.has(o.name);
            gui.checkbox(c, on);
            const st: ui.TextStyle = .{ .size = 11.5, .mono = true, .color = if (on) th.bone else th.bone2 };
            ui.text(c, th.fit(c, o.name, st, 190), st);
            var sp = ui.div(c).grow();
            sp.end();
            th.mono(c, c.print("{d}", .{o.n}), 10.5, th.bone4);
        }
        if (shown == 0) {
            var none = ui.div(c).px(12).py(10);
            defer none.end();
            th.mono(c, if (opts.len == 0) "Nothing to choose from here." else "No match.", 11, th.bone3);
        }
    }
    {
        var foot = ui.div(c).row().wFull().px(12).py(10).itemsCenter().justifyBetween().border(th.rule);
        defer foot.end();
        if (gui.small(c, "Clear", false)) while (picks.n > 0) {
            var copy: [96]u8 = undefined;
            const v = picks.name(0);
            @memcpy(copy[0..v.len], v);
            picks.toggle(copy[0..v.len]);
        };
        if (gui.small(c, "Done", true)) closePicker();
    }
    if (chosen) |name| picks.toggle(name);
}
