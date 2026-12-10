//! 03 Topology · Compare clusters (`T.renderCompare` in design-options/futuristic-ui/
//! topology.js): the hop × cluster matrix (count and worst state per hop) and workload drift
//! (image tag and ready/desired per workload per cluster). The current context comes from
//! `fullGraph()`; other contexts are listed and open their chain at a hop when clicked.
const std = @import("std");
const ui = @import("myzig").ui;
const app = @import("../app_state.zig");
const th = @import("../ui_theme.zig");
const topology = @import("../topology.zig");
const cm = @import("common.zig");

const Stat = struct { count: u32 = 0, bad: u32 = 0, sev: topology.Sev = .ok };

const Cache = struct {
    key: cm.Key = .{},
    stages: [topology.stage_count]Stat = @splat(.{}),
    wls: std.ArrayList(u32) = .empty,
};
var cache: Cache = .{};

fn rebuild(s: *app.State) void {
    cache.stages = @splat(.{});
    if (s.fullGraph()) |g| for (g.nodes) |n| {
        const si = @intFromEnum(n.stage);
        if (si >= topology.stage_count) continue;
        const st = &cache.stages[si];
        st.count += 1;
        if (n.sev != .ok) st.bad += 1;
        st.sev = st.sev.worst(if (n.sev == .unk) .warn else n.sev);
    };
    cache.wls.clearRetainingCapacity();
    for (s.kube.workload_items, 0..) |w, i| {
        if (std.mem.eql(u8, w.kind, "ReplicaSet") or std.mem.eql(u8, w.kind, "Job")) continue;
        cache.wls.append(cm.heap, @intCast(i)) catch {};
    }
    std.mem.sort(u32, cache.wls.items, s.kube.workload_items, struct {
        fn lt(ws: @TypeOf(s.kube.workload_items), a: u32, b: u32) bool {
            const o = std.mem.order(u8, ws[a].namespace, ws[b].namespace);
            return if (o == .eq) std.mem.lessThan(u8, ws[a].name, ws[b].name) else o == .lt;
        }
    }.lt);
}

pub fn draw(s: *app.State, c: *ui.Context) void {
    const pg = cm.page(c);
    if (cache.key.changed(s.gen, &.{})) rebuild(s);
    const ctxs = s.kube.context_items;
    th.pageHeader(c, "03 / Topology / ", "Compare clusters", "Compare clusters", c.print("{d} registered clusters · same chain, side by side", .{ctxs.len}), pg.w);
    th.note(c, "Compare", "Each cell is the worst state of that hop in that cluster. Click a cell to open the cluster's chain at that hop.");
    var gap = ui.div(c).h(14);
    gap.end();
    if (ctxs.len == 0) return cm.empty(c, if (s.kube_loading) "Loading the cluster…" else "No kubeconfig contexts to compare.");
    const hop_w: f32 = 190;
    const n_cols: f32 = @floatFromInt(ctxs.len);
    const col_w = @max(150, (pg.w - hop_w) / n_cols);
    {
        var hr = ui.div(c).row().wFull().itemsStretch();
        defer hr.end();
        var h0 = ui.div(c).w(hop_w).px(10).py(9);
        th.label(c, "Hop", th.bone4);
        h0.end();
        for (ctxs) |x| {
            const on = std.mem.eql(u8, x.name, s.kube.context());
            var h = ui.div(c).column().w(col_w).px(10).py(9).gap(4).clip();
            defer h.end();
            ui.text(c, x.name, .{ .size = 9.5, .weight = .semibold, .mono = true, .color = if (on) th.bone else th.bone3 });
            th.mono(c, c.print("{s}{s} · {s}", .{ cm.provider(x.server, x.name), if (on) c.print(" {s}", .{s.kube.kubernetes_version}) else "", app.eksRegion(x.server) orelse "—" }), 10, th.bone4);
            th.label(c, if (on) "Current" else "Not loaded", if (on) th.sig else th.bone4);
        }
    }
    line(c, th.rule2);
    for (0..topology.stage_count) |si| {
        var row = ui.div(c).row().wFull().h(cm.row_h).itemsCenter();
        defer row.end();
        var h0 = ui.div(c).w(hop_w).px(10);
        th.mono(c, c.print("{d:0>2} · {s}", .{ si + 1, topology.stage_labels[si] }), 11.5, th.bone2);
        h0.end();
        for (ctxs) |x| {
            const on = std.mem.eql(u8, x.name, s.kube.context());
            var cell = ui.div(c).row().w(col_w).px(10).hFull().itemsCenter().control().hover(th.ink1);
            defer cell.end();
            if (cell.clicked()) {
                if (!on) s.switchContext(x.name);
                s.traceStage(@enumFromInt(si));
            }
            if (!on) {
                cm.faint(c, "— open to load");
                continue;
            }
            const st = cache.stages[si];
            if (st.count == 0) cm.faint(c, "— none") else th.status(c, st.sev, if (st.bad > 0) c.print("{d} · {d} alert{s}", .{ st.count, st.bad, if (st.bad > 1) "s" else "" }) else c.print("{d} · nominal", .{st.count}));
        }
        var hl = ui.div(c).absolute().offset(0, cm.row_h - 1).wFull().h(1).bg(th.rule);
        hl.end();
    }
    th.h2(c, "Workload drift · image and readiness");
    const rows = cache.wls.items;
    if (rows.len == 0) return cm.empty(c, if (s.kube_loading) "Loading workloads…" else "No workloads in the loaded cluster.");
    const cols = [_]cm.Col{ .{ .title = "Workload" }, .{ .title = "Kind", .w = 110 }, .{ .title = s.kube.context(), .w = 300 } };
    var tb = cm.table(c, &s.drift_table, &cols, rows.len, cm.tableHeight(rows.len, @max(200, pg.h - 200)));
    while (tb.next()) |r| {
        const w = &s.kube.workload_items[rows[r]];
        const sev = cm.wlSev(w);
        if (tb.clicked()) cm.traceTo(s, c.print("wl:{s}/{s}", .{ w.namespace, w.name }));
        while (tb.cell()) |col| switch (col) {
            0 => cm.name(c, c.print("{s}/{s}", .{ w.namespace, w.name }), .ok),
            1 => cm.m(c, w.kind),
            else => th.status(c, sev, if (w.image.len > 0) c.print("{s} · {d}/{d}", .{ cm.imageTag(w.image), w.ready, w.desired }) else c.print("{d}/{d}", .{ w.ready, w.desired })),
        };
    }
    tb.end();
}

fn line(c: *ui.Context, color: ui.Color) void {
    var l = ui.div(c).wFull().h(1).bg(color);
    l.end();
}
