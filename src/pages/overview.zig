//! 01 Overview: a summary only (`pOverview` in design-options/futuristic-ui/app.js). Five KPIs,
//! four tick-ring gauges with the 75% alert tick, the signals (every issue path, tracing into
//! the chain), and the cluster strip. Derived numbers are cached per (s.gen, namespace).
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const cm = @import("common.zig");

const Gauge = struct { v: ?f64 = null, label: []const u8 = "", sub: []const u8 = "" };

const Sum = struct {
    key: cm.Key = .{},
    nodes: usize = 0,
    hot: usize = 0,
    pods: usize = 0,
    ready: usize = 0,
    restarts: usize = 0,
    oom: usize = 0,
    tg_ok: usize = 0,
    tg_tot: usize = 0,
    crit: usize = 0,
    warn: usize = 0,
    albs: usize = 0,
    gauges: [4]Gauge = @splat(.{}),
    signals: std.ArrayList(u32) = .empty,
};
var sum: Sum = .{};

fn pct(used: f64, total: f64) ?f64 {
    return if (total > 0) @min(100, used / total * 100) else null;
}

fn rebuild(s: *app.State) void {
    const k = &s.kube;
    sum.nodes = k.node_items.len;
    sum.hot = 0;
    var cpu_alloc: f64 = 0;
    var mem_alloc: f64 = 0;
    var pod_cap: f64 = 0;
    for (k.node_items) |n| {
        cpu_alloc += n.cpu_allocatable_millicores;
        mem_alloc += n.memory_allocatable_bytes;
        pod_cap += @floatFromInt(n.pods_capacity);
        var hot = !n.ready or n.pressure.len > 0;
        for (k.node_metrics) |nm| if (std.mem.eql(u8, nm.name, n.name) and (nm.cpu_percent >= 75 or nm.memory_percent >= 75)) {
            hot = true;
        };
        if (hot) sum.hot += 1;
    }
    sum.pods = 0;
    sum.ready = 0;
    sum.restarts = 0;
    sum.oom = 0;
    var cpu_req: f64 = 0;
    var mem_req: f64 = 0;
    var scheduled: f64 = 0;
    for (k.pod_items) |*p| {
        const running = !std.mem.eql(u8, p.phase, "Succeeded") and !std.mem.eql(u8, p.phase, "Failed");
        if (running) {
            cpu_req += p.cpu_request_millicores;
            mem_req += p.memory_request_bytes;
            if (p.node_name.len > 0) scheduled += 1;
        }
        if (!s.inNamespace(p.namespace)) continue;
        sum.pods += 1;
        if (cm.podSev(p) == .ok) sum.ready += 1;
        sum.restarts += p.restarts;
        if (p.oom_killed or std.mem.eql(u8, p.last_termination_reason, "OOMKilled")) sum.oom += 1;
    }
    // Capacity: node metrics against allocatable when there are any, else requests.
    var cpu_used: f64 = 0;
    var mem_used: f64 = 0;
    var cpu_avg: f64 = 0;
    var mem_avg: f64 = 0;
    for (k.node_metrics) |nm| {
        cpu_used += nm.cpu_millicores;
        mem_used += nm.memory_bytes;
        cpu_avg += nm.cpu_percent;
        mem_avg += nm.memory_percent;
    }
    const nmn: f64 = @floatFromInt(k.node_metrics.len);
    if (k.node_metrics.len > 0) {
        sum.gauges[0] = .{ .v = pct(cpu_used, cpu_alloc) orelse cpu_avg / nmn, .label = "CPU usage", .sub = "usage ÷ allocatable" };
        sum.gauges[1] = .{ .v = pct(mem_used, mem_alloc) orelse mem_avg / nmn, .label = "Memory usage", .sub = "usage ÷ allocatable" };
    } else {
        sum.gauges[0] = .{ .v = pct(cpu_req, cpu_alloc), .label = "CPU requests", .sub = "requests ÷ allocatable" };
        sum.gauges[1] = .{ .v = pct(mem_req, mem_alloc), .label = "Memory requests", .sub = "requests ÷ allocatable" };
    }
    sum.gauges[2] = .{ .v = pct(scheduled, pod_cap), .label = "Pod density", .sub = "pods ÷ max pods per node" };
    const eks = app.eksRegion(s.currentServer()) != null;
    sum.gauges[3] = .{ .v = null, .label = "Subnet IPs", .sub = if (eks) "no subnet data for this cluster" else "not an EKS cluster" };
    sum.crit = 0;
    sum.warn = 0;
    sum.albs = 0;
    sum.signals.clearRetainingCapacity();
    sum.tg_ok = 0;
    sum.tg_tot = 0;
    const inv = &s.cloud.inventory;
    if (s.fullGraph()) |g| {
        for (g.issues, 0..) |iss, i| {
            if (iss.namespace.len > 0 and !s.inNamespace(iss.namespace)) continue;
            sum.signals.append(cm.heap, @intCast(i)) catch {};
            if (iss.sev == .crit) sum.crit += 1 else sum.warn += 1;
        }
        std.mem.sort(u32, sum.signals.items, g.issues, struct {
            fn lt(is: []const topology.Issue, a: u32, b: u32) bool {
                return @intFromEnum(is[a].sev) > @intFromEnum(is[b].sev);
            }
        }.lt);
        // Subnets the chain placed nodes in: VPC CNI addresses in use.
        var used: f64 = 0;
        var total: f64 = 0;
        for (g.nodes) |n| {
            if (n.kind == .alb) sum.albs += 1;
            if (n.kind == .target_group) for (inv.target_groups) |tg| if (std.mem.eql(u8, tg.name, n.title)) {
                for (inv.target_health) |h| if (std.mem.eql(u8, h.target_group_arn, tg.arn)) {
                    sum.tg_tot += 1;
                    if (std.ascii.eqlIgnoreCase(h.state, "healthy")) sum.tg_ok += 1;
                };
            };
            if (n.kind != .subnet) continue;
            for (inv.subnets) |sn| if (std.mem.eql(u8, sn.id, n.title) or std.mem.endsWith(u8, n.id, sn.id)) {
                const slash = std.mem.lastIndexOfScalar(u8, sn.cidr_block, '/') orelse continue;
                const bits = std.fmt.parseInt(u6, sn.cidr_block[slash + 1 ..], 10) catch continue;
                if (bits > 30) continue;
                const size: f64 = @as(f64, @floatFromInt(@as(u64, 1) << @intCast(32 - @as(u32, bits)))) - 5;
                total += size;
                used += size - @as(f64, @floatFromInt(sn.available_ip_address_count));
            };
        }
        if (total > 0) sum.gauges[3] = .{ .v = used / total * 100, .label = "Subnet IPs", .sub = "VPC CNI addresses in use" };
    }
}

pub fn draw(s: *app.State, c: *ui.Context) void {
    const pg = cm.page(c);
    const sh = s.glance.scope.hash();
    if (sum.key.changed(s.gen, &.{ s.namespace(), std.mem.asBytes(&sh) })) rebuild(s);
    const ctx = if (s.kube.context().len > 0) s.kube.context() else "no context";
    const server = s.currentServer();
    const region = app.eksRegion(server) orelse (if (s.cloud.region.len > 0) s.cloud.region else "local");
    var account: []const u8 = "";
    if (s.cloud.inventory.identity) |id| if (id.account_id.len >= 8) {
        account = c.print(" · account {s}·····{s}", .{ id.account_id[0..4], id.account_id[id.account_id.len - 4 ..] });
    };
    {
        var hr = cm.headerRow(c);
        defer hr.end();
        th.pageHeader(c, "01 / ", "Overview", ctx, c.print("{s} {s} · {s}{s} · {s}", .{ cm.provider(server, ctx), s.kube.kubernetes_version, region, account, cm.scopeText(c, s) }), pg.w - 130);
        var act = cm.actions(c);
        defer act.end();
        if (th.button(c, "Open chain →", false)) {
            s.go(.topology);
            s.topo_tab = .chain;
        }
    }
    const loaded = s.synced_at_ms > 0 or s.kube.node_items.len > 0;
    if (!loaded and s.kube.issueText().len > 0 and !s.kube_loading) {
        cm.empty(c, s.kube.issueText());
        return;
    }
    // KPIs: five across, or in rows of three or two when the window is narrow, so that no
    // card is too small for its numbers.
    {
        const dash = "—";
        const Kpi = struct { []const u8, []const u8, []const u8, []const u8, topology.Sev };
        const items = [_]Kpi{
            .{ "Nodes", if (loaded) c.print("{d}", .{sum.nodes}) else dash, "", if (sum.hot > 0) c.print("{d} above the 75% line", .{sum.hot}) else "all below 75%", if (sum.hot > 0) .warn else .ok },
            .{ "Pods ready", if (loaded) c.print("{d}", .{sum.ready}) else dash, if (loaded) c.print("/{d}", .{sum.pods}) else "", if (sum.pods > sum.ready) c.print("{d} not ready", .{sum.pods - sum.ready}) else "all ready", if (sum.pods > sum.ready) .crit else .ok },
            .{ "Restarts", if (loaded) c.print("{d}", .{sum.restarts}) else dash, "", if (sum.oom > 0) c.print("{d} OOMKilled container{s}", .{ sum.oom, if (sum.oom > 1) "s" else "" }) else "no OOMKilled", if (sum.oom > 0) .crit else .ok },
            .{ "Targets healthy", if (sum.tg_tot > 0) c.print("{d}", .{sum.tg_ok}) else dash, if (sum.tg_tot > 0) c.print("/{d}", .{sum.tg_tot}) else "", if (sum.tg_tot > 0) "ALB target groups" else "no load balancers", if (sum.tg_ok < sum.tg_tot) .warn else .ok },
            .{ "Issue paths", c.print("{d}", .{sum.crit + sum.warn}), "", c.print("{d} failing · {d} degraded", .{ sum.crit, sum.warn }), if (sum.crit > 0) .crit else if (sum.warn > 0) .warn else .ok },
        };
        const per: usize = if (pg.w >= 1000) 5 else if (pg.w >= 600) 3 else 2;
        const w = (pg.w - 2 - @as(f32, @floatFromInt(per - 1))) / @as(f32, @floatFromInt(per));
        var at: usize = 0;
        while (at < items.len) : (at += per) {
            var row = cardRow(c, at == 0);
            defer row.end();
            for (items[at..@min(at + per, items.len)]) |k| kpi(c, w, k[0], k[1], k[2], k[3], k[4]);
            // A short last row is filled, so it does not show as a block of hairline color.
            if (at + per > items.len) {
                var fill = ui.div(c).grow().bg(th.ink0);
                fill.end();
            }
        }
    }
    th.h2(c, "Capacity · alert line 75%");
    {
        const per: usize = if (pg.w >= 1000) 4 else if (pg.w >= 520) 2 else 1;
        const w = (pg.w - 2 - @as(f32, @floatFromInt(per - 1))) / @as(f32, @floatFromInt(per));
        var at: usize = 0;
        while (at < sum.gauges.len) : (at += per) {
            var row = cardRow(c, at == 0);
            defer row.end();
            for (sum.gauges[at..@min(at + per, sum.gauges.len)], at..) |g, i| ring(c, w, i, if (loaded) g else .{ .label = g.label, .sub = "loading" });
        }
    }
    th.h2(c, "Signals · each one traces into the chain");
    signals(s, c);
    th.h2(c, c.print("Clusters · {d} registered", .{s.kube.context_items.len}));
    strip(s, c, pg);
}

/// A row of cards separated by hairlines. Rows after the first share the hairline above.
fn cardRow(c: *ui.Context, first: bool) ui.Div {
    return ui.div(c).row().wFull().gap(1).px(1).pt(if (first) 1 else 0).pb(1).bg(th.rule).itemsStretch();
}

fn kpi(c: *ui.Context, w: f32, label: []const u8, value: []const u8, small: []const u8, d: []const u8, sev: topology.Sev) void {
    var k = ui.div(c).column().w(w).px(16).pt(14).pb(16).bg(th.ink0).clip();
    defer k.end();
    th.label(c, label, th.bone3);
    {
        var v = ui.div(c).row().pt(14).itemsEnd();
        defer v.end();
        ui.text(c, value, .{ .size = 46, .weight = .bold, .family = th.num_family, .color = if (sev == .ok) th.bone else th.sevColor(sev) });
        if (small.len > 0) ui.text(c, small, .{ .size = 22, .weight = .bold, .family = th.num_family, .color = th.bone4 });
    }
    var dd = ui.div(c).pt(9).w(w - 32);
    ui.text(c, d, .{ .size = 11, .mono = true, .color = th.bone3, .wrap = true });
    dd.end();
}

/// The 60 ticks of a ring gauge, each a thin box turned to its angle (no picture to upload).
/// The tick at 45 (75%) is the lime alert line.
fn ticks(c: *ui.Context, on: usize, color: ui.Color) void {
    for (0..60) |i| {
        const a = @as(f32, @floatFromInt(i)) / 60 * std.math.tau - std.math.pi / 2.0;
        const r0: f32 = if (i == 45) 34 else 41;
        const w: f32 = if (i == 45) 1.5 else 2.4;
        const col = if (i == 45) th.sig else if (i < on) color else th.ink4;
        ui.column(c, .{
            .absolute = true,
            .offset = .{ .x = 56 + @cos(a) * r0, .y = 56 + @sin(a) * r0 - w / 2 },
            .width = .{ .px = 52 - r0 },
            .height = .{ .px = w },
            .background = col,
            .transform = ui.Affine.rotation(a * 180 / std.math.pi),
            .transform_origin = .{ .x = 0, .y = 0.5 },
        });
        ui.end(c);
    }
}

fn ring(c: *ui.Context, w: f32, i: usize, g: Gauge) void {
    var cell = ui.div(c).row().w(w).p(16).gap(16).itemsCenter().bg(th.ink0).clip();
    defer cell.end();
    const sev: topology.Sev = if (g.v) |v| th.pctSev(v) else .ok;
    {
        var box = ui.div(c).size(112, 112);
        defer box.end();
        _ = i;
        ticks(c, if (g.v) |v| @intFromFloat(@round(std.math.clamp(v, 0, 100) / 100 * 60)) else 0, if (sev == .ok) th.bone else th.sevColor(sev));
        var mid = ui.div(c).absolute().size(112, 112).column().gap(2).center();
        defer mid.end();
        ui.text(c, if (g.v) |v| c.print("{d:.0}", .{v}) else "—", .{ .size = 30, .weight = .bold, .family = th.num_family, .color = th.bone });
        if (g.v != null) th.mono(c, "PERCENT", 10, th.bone4);
    }
    // What the dial leaves of the card: the explanation wraps in it, the rest is cut to it.
    const room = @max(40, w - 32 - 112 - 16);
    ui.column(c, .{ .gap = 8, .width = .{ .px = room } });
    const label_style: ui.TextStyle = .{ .size = 10, .weight = .semibold, .mono = true, .color = th.bone2 };
    ui.text(c, th.fit(c, th.upper(c, g.label), label_style, room), label_style);
    ui.text(c, g.sub, .{ .size = 11, .mono = true, .color = th.bone3, .wrap = true });
    if (g.v == null) th.statusIn(c, .unk, "no data", room) else if (sev == .ok) th.statusIn(c, .ok, "below the 75% line", room) else th.statusIn(c, sev, if (sev == .crit) "above 90%" else "above the 75% line", room);
    ui.end(c);
}

/// The short hop names of an issue path (`PFX` in the prototype).
fn hopName(id: []const u8) []const u8 {
    const colon = std.mem.indexOfScalar(u8, id, ':') orelse return id;
    const p = id[0..colon];
    const map = [_][2][]const u8{ .{ "wl", "workload" }, .{ "ing", "ingress" }, .{ "cert", "acm" } };
    for (map) |e| if (std.mem.eql(u8, e[0], p)) return e[1];
    return p;
}

fn signals(s: *app.State, c: *ui.Context) void {
    var list = ui.div(c).column().wFull().gap(1).p(1).bg(th.rule);
    defer list.end();
    const g = s.fullGraph();
    // The API did not answer: say why, instead of calling an unread cluster nominal.
    const failed = s.kube.issueText();
    if (failed.len > 0 and s.kube.node_items.len == 0 and s.kube.namespace_items.len == 0) {
        var row = ui.div(c).row().wFull().gap(16).px(16).py(12).itemsCenter().bg(th.ink0);
        defer row.end();
        var p = ui.div(c).w(92);
        th.pill(c, .crit, "No access");
        p.end();
        var t = ui.div(c).grow();
        defer t.end();
        ui.text(c, failed, .{ .size = 12, .mono = true, .color = th.crit, .wrap = true });
        return;
    }
    if (g == null or sum.signals.items.len == 0) {
        var row = ui.div(c).row().wFull().gap(16).px(16).py(12).itemsCenter().bg(th.ink0);
        defer row.end();
        var p = ui.div(c).w(92);
        th.pill(c, .ok, "Nominal");
        p.end();
        ui.text(c, if (s.kube_loading and s.synced_at_ms == 0) "Loading the cluster…" else c.print("No issue paths in {s}. Every evidence-backed link is nominal.", .{s.kube.context()}), .{ .size = 13, .color = th.bone });
        return;
    }
    const graph = g.?;
    const max_rows = 60;
    for (sum.signals.items[0..@min(sum.signals.items.len, max_rows)]) |ii| {
        if (ii >= graph.issues.len) continue;
        const iss = &graph.issues[ii];
        var row = ui.div(c).row().wFull().gap(16).px(16).py(12).itemsCenter().control().bg(th.ink0).hover(th.ink1);
        defer row.end();
        if (row.clicked()) s.traceIssue(iss.id);
        var p = ui.div(c).w(92);
        th.pill(c, iss.sev, iss.sev.label());
        p.end();
        {
            var mid = ui.div(c).column().grow().gap(4).clip();
            defer mid.end();
            ui.text(c, iss.title, .{ .size = 13, .color = th.bone });
            // The first thing Kubernetes or AWS says about it, so the cause shows without a click.
            if (iss.detail.len > 0) {
                const first = iss.detail[0 .. std.mem.indexOfScalar(u8, iss.detail, '\n') orelse iss.detail.len];
                th.mono(c, first, 11, th.sevColor(iss.sev));
            }
            var path = ui.div(c).row().clip();
            defer path.end();
            for (iss.path, 0..) |ni, j| {
                if (ni >= graph.nodes.len) continue;
                if (j > 0) th.mono(c, " › ", 10.5, th.bone4);
                const root = ni == iss.root;
                ui.text(c, hopName(graph.nodes[ni].id), .{ .size = 10.5, .mono = true, .weight = if (root) .semibold else .regular, .color = if (root) th.bone2 else th.bone4 });
            }
        }
        if (row.hovered()) th.label(c, "Trace in chain →", th.sig);
    }
    if (sum.signals.items.len > max_rows) {
        var more = ui.div(c).row().wFull().px(16).py(10).control().bg(th.ink0).hover(th.ink1);
        defer more.end();
        if (more.clicked()) {
            s.go(.topology);
            s.topo_tab = .chain;
        }
        th.mono(c, c.print("{d} more issue paths · open the chain →", .{sum.signals.items.len - max_rows}), 11, th.bone3);
    }
}

fn strip(s: *app.State, c: *ui.Context, pg: cm.Page) void {
    const items = s.kube.context_items;
    if (items.len == 0) {
        cm.empty(c, "No kubeconfig contexts. Add a cluster from Clusters · Sources.");
        return;
    }
    const cols: usize = std.math.clamp(@as(usize, @intFromFloat(@floor((pg.w + 1) / 241))), 1, items.len);
    const w = (pg.w - 2 - @as(f32, @floatFromInt(cols - 1))) / @as(f32, @floatFromInt(cols));
    var grid = ui.div(c).column().wFull().gap(1).p(1).bg(th.rule);
    defer grid.end();
    var i: usize = 0;
    while (i < items.len) : (i += cols) {
        var row = ui.div(c).row().wFull().gap(1).itemsStretch();
        defer row.end();
        for (0..cols) |j| {
            if (i + j >= items.len) {
                var pad = ui.div(c).w(w).bg(th.ink0);
                pad.end();
                continue;
            }
            const x = items[i + j];
            const on = std.mem.eql(u8, x.name, s.kube.context());
            var card = ui.div(c).column().w(w).px(16).py(14).control().bg(th.ink0).hover(th.ink1).clip();
            defer card.end();
            if (card.clicked() and !on) s.switchContext(x.name);
            if (on) {
                var top = ui.div(c).absolute().offset(-16, -14).w(w).h(2).bg(th.sig);
                top.end();
                const bad = sum.crit + sum.warn;
                if (s.kube.issueText().len > 0 and s.kube.node_items.len == 0 and s.kube.namespace_items.len == 0)
                    th.status(c, .crit, "no access")
                else
                    th.status(c, if (sum.crit > 0) .crit else if (bad > 0) .warn else .ok, if (bad > 0) c.print("{d} issue paths", .{bad}) else "nominal");
            } else th.status(c, .unk, "not loaded · click to switch");
            // The card's width less its padding: long names and servers end in "…" inside it.
            const text_w = w - 32;
            const small: ui.TextStyle = .{ .size = 10.5, .mono = true, .color = th.bone3 };
            var nm = ui.div(c).pt(10);
            const name_style: ui.TextStyle = .{ .size = 13, .weight = .semibold, .mono = true, .color = th.bone };
            ui.text(c, th.fit(c, x.name, name_style, text_w), name_style);
            nm.end();
            const region = app.eksRegion(x.server) orelse "—";
            var m1 = ui.div(c).pt(4);
            ui.text(c, th.fit(c, c.print("{s}{s} · {s}", .{ cm.provider(x.server, x.name), if (on) c.print(" {s}", .{s.kube.kubernetes_version}) else "", region }), small, text_w), small);
            m1.end();
            var m2 = ui.div(c).pt(4);
            ui.text(c, th.fit(c, if (on) c.print("{d} nodes · {d} pods · {d} ALB", .{ s.kube.node_items.len, s.kube.pod_items.len, sum.albs }) else x.server, small, text_w), small);
            m2.end();
        }
    }
}
