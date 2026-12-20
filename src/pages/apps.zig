//! 03 Apps: one row per owner workload (Deployment, StatefulSet, DaemonSet, CronJob) with a
//! one-line health sentence and its whole route as small hop boxes, the failing hop in red.
//! A click opens the row in place: its pods, its resources and its next steps. The list is a view
//! of the chain's graph, so nothing new is loaded; it is rebuilt only when the snapshot, the
//! namespace scope, the filter text or a chip changes.
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const km = @import("../kube_model.zig");
const glance = @import("../glance.zig");
const cm = @import("common.zig");
const gui = @import("glance_ui.zig");
const copy_text = @import("../copy_text.zig");

const Hop = struct { text: []const u8, sev: topology.Sev };

const Pod = struct { name: []const u8, say: []const u8, sev: topology.Sev };

const App = struct {
    id: []const u8,
    name: []const u8,
    ns: []const u8,
    kind: []const u8,
    sev: topology.Sev,
    summary: []const u8,
    hops: []const Hop,
    pods: []const Pod,
    requests: []const u8,
    limits: []const u8,
    used: []const u8,
    used_sev: topology.Sev,
    hpa: []const u8,
    cmd: []const u8,
};

var arena: ?std.heap.ArenaAllocator = null;
var key: cm.Key = .{};
var all: std.ArrayList(App) = .empty;
var vis_key: cm.Key = .{};
var vis: std.ArrayList(u32) = .empty;
var counts_total: [3]usize = .{ 0, 0, 0 };
var filter: ui.TextBuffer = .{};
var f_fail = false;
var f_warn = false;
var f_ok = false;
var open_buf: [160]u8 = undefined;
var open_len: usize = 0;

pub const Counts = struct { total: usize, fail: usize };

/// Apps in the namespaces in scope, for the rail.
pub fn counts(s: *app.State) Counts {
    ensure(s);
    var n: usize = 0;
    var f: usize = 0;
    for (all.items) |a| if (s.inNamespace(a.ns)) {
        n += 1;
        if (a.sev == .crit) f += 1;
    };
    return .{ .total = n, .fail = f };
}

fn ensure(s: *app.State) void {
    if (key.changed(s.gen, &.{})) rebuild(s);
}

fn stageHop(a: std.mem.Allocator, g: *topology.Graph, nodes: []const u32, word: []const u8) ?Hop {
    if (nodes.len == 0) return null;
    var sev: topology.Sev = .ok;
    for (nodes) |ni| sev = sev.worst(g.nodes[ni].sev);
    const text = if (nodes.len > 1) std.fmt.allocPrint(a, "{d} {s}", .{ nodes.len, word }) catch word else word;
    return .{ .text = text, .sev = sev };
}

fn rebuild(s: *app.State) void {
    if (arena) |*ar| _ = ar.reset(.retain_capacity) else arena = .init(cm.heap);
    const a = arena.?.allocator();
    all.clearRetainingCapacity();
    const g = s.fullGraph() orelse return;
    const k = &s.kube;
    var scratch: std.heap.ArenaAllocator = .init(cm.heap);
    defer scratch.deinit();
    const sa = scratch.allocator();
    // Lookups: workload and pod by namespace and name, metrics by pod, the first problem of each workload node.
    var wl_by: std.StringHashMapUnmanaged(u32) = .empty;
    for (k.workload_items, 0..) |w, i| wl_by.put(sa, std.fmt.allocPrint(sa, "{s}\x00{s}", .{ w.namespace, w.name }) catch continue, @intCast(i)) catch {};
    var pod_by: std.StringHashMapUnmanaged(u32) = .empty;
    for (k.pod_items, 0..) |p, i| pod_by.put(sa, std.fmt.allocPrint(sa, "{s}\x00{s}", .{ p.namespace, p.name }) catch continue, @intCast(i)) catch {};
    var met_by: std.StringHashMapUnmanaged(u32) = .empty;
    for (k.pod_metrics, 0..) |m, i| met_by.put(sa, std.fmt.allocPrint(sa, "{s}\x00{s}", .{ m.namespace, m.name }) catch continue, @intCast(i)) catch {};
    const evidence = sa.alloc(?[]const u8, g.nodes.len) catch return;
    @memset(evidence, null);
    for (g.issues) |iss| for (iss.path) |ni| if (ni < g.nodes.len and g.nodes[ni].stage == .wl and evidence[ni] == null) {
        evidence[ni] = if (iss.detail.len > 0) iss.detail[0 .. std.mem.indexOfScalar(u8, iss.detail, '\n') orelse iss.detail.len] else iss.impact;
    };
    for (g.nodes, 0..) |n, ni| {
        if (n.stage != .wl or n.lane != .main) continue;
        // Everything downstream on the main lane, by stage.
        var pods: std.ArrayList(u32) = .empty;
        var svcs: std.ArrayList(u32) = .empty;
        var ings: std.ArrayList(u32) = .empty;
        var tgs: std.ArrayList(u32) = .empty;
        var albs: std.ArrayList(u32) = .empty;
        var seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
        var queue: std.ArrayList(u32) = .empty;
        queue.append(sa, @intCast(ni)) catch continue;
        seen.put(sa, @intCast(ni), {}) catch {};
        var qi: usize = 0;
        while (qi < queue.items.len) : (qi += 1) {
            const at = queue.items[qi];
            for (g.edges_out[at]) |ei| {
                const to = g.edges[ei].b;
                if (seen.contains(to) or g.nodes[to].lane != .main) continue;
                seen.put(sa, to, {}) catch {};
                switch (g.nodes[to].stage) {
                    .pod => pods.append(sa, to) catch {},
                    .svc => svcs.append(sa, to) catch {},
                    .ing => ings.append(sa, to) catch {},
                    .tg => tgs.append(sa, to) catch {},
                    .alb => albs.append(sa, to) catch {},
                    .eps, .rule => {},
                    else => continue,
                }
                queue.append(sa, to) catch {};
            }
        }
        var hops: std.ArrayList(Hop) = .empty;
        if (stageHop(a, g, pods.items, "pods")) |h| hops.append(a, if (pods.items.len == 1) .{ .text = "1 pod", .sev = h.sev } else h) catch {};
        if (stageHop(a, g, svcs.items, "svc")) |h| hops.append(a, h) catch {};
        if (stageHop(a, g, ings.items, "ingress")) |h| hops.append(a, h) catch {};
        if (tgs.items.len > 0) {
            var h = stageHop(a, g, tgs.items, "tg").?;
            if (tgs.items.len == 1) h.text = std.fmt.allocPrint(a, "tg {s}", .{health(s, g.nodes[tgs.items[0]].title)}) catch "tg";
            hops.append(a, h) catch {};
        }
        if (albs.items.len > 0) hops.append(a, .{ .text = std.fmt.allocPrint(a, "{s}", .{g.nodes[albs.items[0]].title}) catch "alb", .sev = g.nodes[albs.items[0]].sev }) catch {};
        var sev = n.sev;
        for (pods.items) |pi| sev = sev.worst(g.nodes[pi].sev);
        const wi = wl_by.get(std.fmt.allocPrint(sa, "{s}\x00{s}", .{ n.namespace, n.title }) catch "");
        const w: ?km.Workload = if (wi) |i| k.workload_items[i] else null;
        var sum: std.Io.Writer.Allocating = .init(a);
        if (w) |x| sum.writer.print("{d}/{d} ready", .{ x.ready, x.desired }) catch {} else sum.writer.print("{d} pods", .{pods.items.len}) catch {};
        if (evidence[ni]) |e| if (sev != .ok) sum.writer.print(" · {s}", .{e}) catch {};
        if (sev != .ok and ings.items.len == 0 and svcs.items.len > 0) sum.writer.writeAll(" · no ingress") catch {};
        // The pods, and the most the app uses.
        var plist: std.ArrayList(Pod) = .empty;
        var cpu_req: f64 = 0;
        var cpu_lim: f64 = 0;
        var mem_req: f64 = 0;
        var mem_lim: f64 = 0;
        var cpu_use: f64 = 0;
        var mem_use: f64 = 0;
        var mem_pct: f64 = 0;
        var got_pod = false;
        for (pods.items) |pi| {
            const pn = &g.nodes[pi];
            plist.append(a, .{ .name = a.dupe(u8, glance.objectName(pn.id)) catch "", .say = a.dupe(u8, pn.sub) catch "", .sev = pn.sev }) catch {};
            const key_s = std.fmt.allocPrint(sa, "{s}\x00{s}", .{ pn.namespace, pn.title }) catch continue;
            if (pod_by.get(key_s)) |i| {
                const p = &k.pod_items[i];
                if (!got_pod) {
                    cpu_req = p.cpu_request_millicores;
                    cpu_lim = p.cpu_limit_millicores;
                    mem_req = p.memory_request_bytes;
                    mem_lim = p.memory_limit_bytes;
                    got_pod = true;
                }
                if (met_by.get(key_s)) |mi| {
                    const m = k.pod_metrics[mi];
                    cpu_use = @max(cpu_use, m.cpu_millicores);
                    mem_use = @max(mem_use, m.memory_bytes);
                    if (p.memory_limit_bytes > 0) mem_pct = @max(mem_pct, m.memory_bytes / p.memory_limit_bytes * 100);
                }
            }
        }
        if (sev == .ok and cpu_use > 0 and cpu_req > 0) sum.writer.print(" · {d:.0}% CPU of request", .{@min(999, cpu_use / cpu_req * 100)}) catch {};
        var hpa: []const u8 = "none";
        for (k.autoscaler_items) |h| if (std.mem.eql(u8, h.kind, "HorizontalPodAutoscaler") and std.mem.eql(u8, h.namespace, n.namespace) and std.mem.endsWith(u8, h.target, n.title)) {
            hpa = std.fmt.allocPrint(a, "{d}–{d} replicas, now {s}", .{ h.min_replicas, h.max_replicas, h.current }) catch "yes";
        };
        const kind_word = if (n.kind_name.len > 0) n.kind_name else n.kind.label();
        all.append(cm.heap, .{
            .id = a.dupe(u8, n.id) catch "",
            .name = a.dupe(u8, n.title) catch "",
            .ns = a.dupe(u8, n.namespace) catch "",
            .kind = kind_word,
            .sev = sev,
            .summary = sum.written(),
            .hops = hops.items,
            .pods = plist.items,
            .requests = std.fmt.allocPrint(a, "{s} · {s}", .{ cpuText(a, cpu_req), bytesText(a, mem_req) }) catch "",
            .limits = std.fmt.allocPrint(a, "{s} · {s}", .{ cpuText(a, cpu_lim), if (mem_lim > 0) bytesText(a, mem_lim) else "none" }) catch "",
            .used = std.fmt.allocPrint(a, "{s} · {s}", .{ cpuText(a, cpu_use), bytesText(a, mem_use) }) catch "",
            .used_sev = th.pctSev(mem_pct),
            .hpa = hpa,
            .cmd = std.fmt.allocPrint(a, "kubectl -n {s} describe {s} {s}", .{ n.namespace, lowerKind(a, kind_word), n.title }) catch "",
        }) catch {};
    }
    std.mem.sort(App, all.items, {}, struct {
        fn lt(_: void, x: App, y: App) bool {
            if (x.sev != y.sev) return @backingInt(x.sev) > @backingInt(y.sev);
            return std.mem.order(u8, x.name, y.name) == .lt;
        }
    }.lt);
}

fn lowerKind(a: std.mem.Allocator, k: []const u8) []const u8 {
    const out = a.alloc(u8, k.len) catch return k;
    return std.ascii.lowerString(out, k);
}

fn cpuText(a: std.mem.Allocator, m: f64) []const u8 {
    if (m <= 0) return "—";
    return if (m >= 1000) std.fmt.allocPrint(a, "{d:.1}", .{m / 1000}) catch "" else std.fmt.allocPrint(a, "{d:.0}m", .{m}) catch "";
}

fn bytesText(a: std.mem.Allocator, b: f64) []const u8 {
    if (b <= 0) return "—";
    const mib = b / (1024 * 1024);
    return if (mib >= 1024) std.fmt.allocPrint(a, "{d:.1}Gi", .{mib / 1024}) catch "" else std.fmt.allocPrint(a, "{d:.0}Mi", .{mib}) catch "";
}

/// "7/10" targets healthy of a target group, by its name.
fn health(s: *app.State, name: []const u8) []const u8 {
    const inv = &s.cloud.inventory;
    var ok: usize = 0;
    var tot: usize = 0;
    for (inv.target_groups) |tg| if (std.mem.eql(u8, tg.name, name)) {
        for (inv.target_health) |h| if (std.mem.eql(u8, h.target_group_arn, tg.arn)) {
            tot += 1;
            if (!std.ascii.eqlIgnoreCase(h.state, "unhealthy")) ok += 1;
        };
    };
    if (tot == 0) return "";
    const a = arena.?.allocator();
    return std.fmt.allocPrint(a, "{d}/{d}", .{ ok, tot }) catch "";
}

fn rebuildVisible(s: *app.State, q: []const u8) void {
    vis.clearRetainingCapacity();
    counts_total = .{ 0, 0, 0 };
    for (all.items, 0..) |a, i| {
        if (!s.inNamespace(a.ns)) continue;
        if (q.len > 0 and !cm.matches(&.{ a.name, a.ns, a.kind, a.summary }, q)) continue;
        counts_total[glance.bucket(a.sev)] += 1;
        const any = f_fail or f_warn or f_ok;
        if (any and !((f_fail and a.sev == .crit) or (f_warn and a.sev == .warn) or (f_ok and (a.sev == .ok or a.sev == .unk)))) continue;
        vis.append(cm.heap, @intCast(i)) catch {};
    }
}

pub fn draw(s: *app.State, c: *ui.Context) void {
    const pg = cm.page(c);
    ensure(s);
    const q = std.mem.trim(u8, filter.text(), " \t");
    var b: [48]u8 = undefined;
    const st = std.fmt.bufPrint(&b, "{d}{d}{d}", .{ @intFromBool(f_fail), @intFromBool(f_warn), @intFromBool(f_ok) }) catch "";
    if (vis_key.changed(s.gen, &.{ s.namespace(), q, st, &std.mem.toBytes(s.glance.scope.hash()) })) rebuildVisible(s, q);
    const n_scope = counts_total[0] + counts_total[1] + counts_total[2];
    th.pageHeader(c, "03 / ", "Apps", "Apps", c.print("{d} app{s} · grouped by owner workload · worst first · {s}", .{ n_scope, if (n_scope == 1) "" else "s", cm.scopeText(c, s) }), pg.w);
    {
        var bar = ui.div(c).row().wFull().gap(8).pb(12).itemsCenter();
        defer bar.end();
        var f = ui.div(c).row().w(300).h(28).px(10).itemsCenter().bg(th.ink1).border(th.rule2);
        _ = ui.textField(c, &filter, .{ .placeholder = "Filter apps", .width = .fill, .bare = true, .size = 12 });
        f.end();
        if (gui.chip(c, "Failing", counts_total[0], .crit, f_fail)) f_fail = !f_fail;
        if (gui.chip(c, "Degraded", counts_total[1], .warn, f_warn)) f_warn = !f_warn;
        if (gui.chip(c, "Healthy", counts_total[2], .plain, f_ok)) f_ok = !f_ok;
    }
    if (s.kube_loading and s.synced_at_ms == 0) return cm.empty(c, "Loading the cluster…");
    if (vis.items.len == 0) return cm.empty(c, if (all.items.len == 0) "No workload has pods in this cluster yet." else "No app matches.");
    var l = gui.list(c);
    defer l.end();
    for (vis.items[0..@min(vis.items.len, 300)]) |i| appRow(s, c, &all.items[i]);
}

fn appRow(s: *app.State, c: *ui.Context, a: *const App) void {
    const open = open_len > 0 and std.mem.eql(u8, open_buf[0..open_len], a.id);
    var box = ui.div(c).column().wFull().bg(th.ink0);
    defer box.end();
    {
        var row = ui.div(c).row().wFull().gap(14).px(16).py(11).itemsCenter().control().bg(if (open) th.ink1 else th.ink0).hover(th.ink1);
        defer row.end();
        if (row.clicked()) {
            if (open) open_len = 0 else {
                const n = @min(a.id.len, open_buf.len);
                @memcpy(open_buf[0..n], a.id[0..n]);
                open_len = n;
            }
        }
        var sq = ui.div(c).size(8, 8).bg(if (a.sev == .ok or a.sev == .unk) th.ink0 else th.sevColor(a.sev)).border(if (a.sev == .ok or a.sev == .unk) th.bone3 else th.sevColor(a.sev));
        sq.end();
        {
            var nm = ui.div(c).column().w(220).gap(2).clip();
            defer nm.end();
            ui.text(c, a.name, .{ .size = 13, .color = th.bone });
            th.mono(c, c.print("{s} · {s}", .{ a.ns, a.kind }), 10.5, th.bone4);
        }
        {
            const hs: ui.TextStyle = .{ .size = 11, .mono = true };
            var hops_w: f32 = 0;
            for (a.hops) |h| hops_w += c.text.width(h.text, hs) + 12 + 2 + 6 + 8;
            // A fixed width: a long sentence is cut here, and never pushes the hops out of the row.
            const room = @max(120, cm.page(c).w - 2 - 32 - 8 - 220 - 28 - hops_w);
            var sum = ui.div(c).row().w(room).clip();
            defer sum.end();
            th.mono(c, a.summary, 11, th.bone3);
        }
        var sp = ui.div(c).grow();
        sp.end();
        var hops = ui.div(c).row().gap(6).itemsCenter();
        defer hops.end();
        for (a.hops, 0..) |h, i| {
            if (i > 0) th.mono(c, "›", 11, th.bone4);
            const col = if (h.sev == .crit or h.sev == .warn) th.sevColor(h.sev) else th.bone2;
            var hb = ui.div(c).px(6).py(3).border(if (h.sev == .crit or h.sev == .warn) col.alpha(0.55) else th.rule2);
            defer hb.end();
            th.mono(c, h.text, 11, col);
        }
    }
    if (open) details(s, c, a);
}

fn details(s: *app.State, c: *ui.Context, a: *const App) void {
    var d = ui.div(c).row().wFull().gap(18).pl(40).pr(16).pt(12).pb(14).bg(th.ink1);
    defer d.end();
    const col_w = (cm.page(c).w - 40 - 16 - 36) / 3;
    {
        var col = ui.div(c).column().w(col_w).gap(5);
        defer col.end();
        th.label(c, "Pods", th.bone4);
        for (a.pods[0..@min(a.pods.len, 8)]) |p| th.status(c, p.sev, c.print("{s} · {s}", .{ p.name, firstWord(p.say) }));
        if (a.pods.len > 8) th.mono(c, c.print("+{d} more", .{a.pods.len - 8}), 10.5, th.bone4);
        if (a.pods.len == 0) th.mono(c, "no pods", 11, th.bone4);
    }
    {
        var col = ui.div(c).column().w(col_w).gap(6);
        defer col.end();
        th.label(c, "Resources", th.bone4);
        gui.kv(c, "requests", a.requests, th.bone2);
        gui.kv(c, "limits", a.limits, th.bone2);
        gui.kv(c, "used (max)", a.used, if (a.used_sev == .ok) th.bone2 else th.sevColor(a.used_sev));
        gui.kv(c, "HPA", a.hpa, th.bone2);
    }
    {
        var col = ui.div(c).column().w(col_w).gap(8);
        defer col.end();
        th.label(c, "Next step", th.bone4);
        var r = ui.div(c).row().gap(6);
        {
            defer r.end();
            if (gui.small(c, "Events", false)) {
                s.go(.resources);
                s.res_tab = .events;
                s.res_filter[@backingInt(app.ResTab.events)].set(a.name);
            }
            if (gui.small(c, "Copy", false)) copyApp(s, c, a);
            if (gui.small(c, if (s.glance.pinned(a.id)) "Unpin" else "Pin", false)) s.glance.togglePin(a.id);
            if (gui.small(c, "Trace →", true)) cm.traceTo(s, a.id);
        }
        cm.copyCmd(s, c, a.cmd);
    }
}

fn firstWord(t: []const u8) []const u8 {
    return t[0 .. std.mem.indexOf(u8, t, " ·") orelse t.len];
}

fn copyApp(s: *app.State, c: *ui.Context, a: *const App) void {
    const text = copy_text.object(c.alloc(), s.fullGraph(), a.id, s.kube.context()) catch return;
    s.copyText(c, text, a.name);
}
